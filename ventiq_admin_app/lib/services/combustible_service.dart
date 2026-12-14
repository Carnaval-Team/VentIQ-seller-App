/// Acceso al sub-libro de combustibles por isotanque.
///
/// Todo pasa por RPC (`fn_combustible_*`) o por una lectura mínima del catálogo
/// para decidir si la tienda tiene combustibles. No hay escrituras directas ni
/// cálculo local de saldos: las cifras son las que devuelve el servidor.
///
/// Las acciones de la fase 6 (`recibirMas`, `registrarMerma`, `asignarInicial`)
/// devuelven el `jsonb` crudo del servidor y traducen sus errores con
/// `mensajeErrorCombustible`, para que ninguna pantalla muestre un código.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/combustible.dart';
import '../models/combustible_liquidacion.dart';
import '../utils/combustible_acciones.dart';
import '../utils/combustible_liquidacion.dart';
import '../utils/formato_combustible.dart';
import 'compra_service.dart';

class CombustibleException implements Exception {
  const CombustibleException(this.mensaje, {this.codigo});

  final String mensaje;
  final String? codigo;

  @override
  String toString() => mensaje;
}

/// Zona del almacén donde puede entrar una recepción de combustible.
class UbicacionCombustible {
  const UbicacionCombustible({
    required this.id,
    this.denominacion = '',
    this.almacen = '',
  });

  final int id;
  final String denominacion;
  final String almacen;

  /// `Zona A · Almacén principal`, sin repetir el almacén si no lo hay.
  String get etiqueta {
    final zona = denominacion.isEmpty ? 'Zona $id' : denominacion;
    return almacen.isEmpty ? zona : '$zona · $almacen';
  }
}

/// Compra con pendiente de recibir de un producto combustible concreto.
class CompraPendienteCombustible {
  const CompraPendienteCombustible({
    required this.idCompra,
    this.numeroCompra = 0,
    this.pendiente = 0,
    this.isotanque,
  });

  final int idCompra;
  final int numeroCompra;
  final double pendiente;
  final String? isotanque;

  String get referencia =>
      numeroCompra > 0 ? 'compra #$numeroCompra' : 'compra $idCompra';
}

class CombustibleService {
  static final SupabaseClient _supabase = Supabase.instance.client;

  /// ¿La tienda tiene al menos un producto marcado como combustible?
  ///
  /// Es la condición que decide si se pinta la pestaña. Selecciona solo `id`
  /// y una fila: la pestaña no se paga cuando la tienda no vende combustible.
  static Future<bool> tieneCombustibles(int idTienda) async {
    final response = await _supabase
        .from('app_dat_producto')
        .select('id')
        .eq('id_tienda', idTienda)
        .eq('es_combustible', true)
        .isFilter('deleted_at', null)
        .limit(1);
    return (response as List).isNotEmpty;
  }

  /// Resumen por producto e isotanque. Sin fechas devuelve todo el histórico.
  static Future<CombustibleResumen> resumen({
    required int idTienda,
    DateTime? desde,
    DateTime? hasta,
  }) async {
    final response = await _supabase.rpc(
      'fn_combustible_resumen',
      params: {
        'p_id_tienda': idTienda,
        'p_desde': _fechaParametro(desde),
        'p_hasta': _fechaParametro(hasta),
      },
    );
    return CombustibleResumen.fromJson(_asMap(response, 'el resumen'));
  }

  /// Movimientos de un isotanque (recepciones, mermas, iniciales y ventas
  /// asignadas), ordenados por fecha descendente en el servidor.
  static Future<CombustibleDetalle> detalle({
    required int idTienda,
    required int idProducto,
    required String isotanque,
    DateTime? desde,
    DateTime? hasta,
  }) async {
    final etiqueta = isotanque.trim();
    if (etiqueta.isEmpty) {
      throw const CombustibleException(
        'Indica el isotanque a consultar.',
        codigo: 'ISOTANQUE_REQUERIDO',
      );
    }
    final response = await _supabase.rpc(
      'fn_combustible_detalle',
      params: {
        'p_id_tienda': idTienda,
        'p_id_producto': idProducto,
        'p_isotanque': etiqueta,
        'p_desde': _fechaParametro(desde),
        'p_hasta': _fechaParametro(hasta),
      },
    );
    return CombustibleDetalle.fromJson(_asMap(response, 'el detalle'));
  }

  // =========================================================================
  // Acciones del isotanque (fase 6)
  // =========================================================================

  /// «Recibir más»: recepción libre de combustible.
  ///
  /// El servidor crea la recepción, la completa (mueve stock) y escribe la fila
  /// del isotanque en **una sola transacción**: o entra todo o no entra nada.
  /// La RPC no acepta fecha, así que la entrada queda con la fecha del registro.
  ///
  /// Devuelve el `jsonb` de `fn_combustible_recibir_mas`:
  /// `{status, idempotent_replay, id_movimiento, id_operacion, isotanque,
  /// cantidad, tipo, mensaje}`.
  ///
  /// [idempotencyKey] debe crearse UNA vez por formulario
  /// (`FondoInversionService.newIdempotencyKey()`) y reutilizarse al reintentar:
  /// la misma clave devuelve `idempotent_replay: true` en vez de duplicar.
  static Future<Map<String, dynamic>> recibirMas({
    required int idTienda,
    required int idProducto,
    required String isotanque,
    required double cantidad,
    double? precioUnitario,
    int? idUbicacion,
    String? nota,
    required String idempotencyKey,
  }) {
    final etiqueta = _isotanqueRequerido(isotanque);
    return _rpcAccion('fn_combustible_recibir_mas', 'la recepción', {
      'p_id_tienda': idTienda,
      'p_id_producto': idProducto,
      'p_isotanque': etiqueta,
      'p_cantidad': cantidad,
      'p_precio_unitario': precioUnitario,
      'p_id_ubicacion': idUbicacion,
      'p_nota': _textoOpcional(nota),
      'p_idempotency_key': idempotencyKey,
    });
  }

  /// «Mermar»: extracción con motivo «Merma» + fila del isotanque.
  ///
  /// El motivo no se elige: la RPC solo admite el agregable
  /// ([motivoMermaCombustible]) y rechaza cualquier otro.
  ///
  /// [unidad] solo se usa para redactar el error de existencia con la unidad del
  /// producto («quedan 3 L», no «quedan 3»).
  static Future<Map<String, dynamic>> registrarMerma({
    required int idTienda,
    required int idProducto,
    String? isotanque,
    required double cantidad,
    String motivo = motivoMermaCombustible,
    int? idOperacion,
    String? nota,
    required String idempotencyKey,
    String unidad = unidadCombustiblePorDefecto,
  }) {
    final etiqueta = (isotanque ?? '').trim();
    return _rpcAccion(
      'fn_combustible_registrar_merma',
      'la merma',
      {
        'p_id_tienda': idTienda,
        'p_id_producto': idProducto,
        'p_isotanque': etiqueta.isEmpty ? null : _isotanqueRequerido(etiqueta),
        'p_cantidad': cantidad,
        'p_motivo': motivo,
        'p_id_operacion': idOperacion,
        'p_nota': _textoOpcional(nota),
        'p_idempotency_key': idempotencyKey,
      },
      unidad: unidad,
    );
  }

  /// «Existencia inicial»: atribuye al isotanque el stock que ya existe.
  ///
  /// No mueve stock real ni crea operación, y la RPC no recibe clave de
  /// idempotencia: el candado es de negocio (una sola inicial por isotanque,
  /// error `INICIAL_YA_ASIGNADA`).
  static Future<Map<String, dynamic>> asignarInicial({
    required int idTienda,
    required int idProducto,
    required String isotanque,
    required double cantidad,
    String? nota,
  }) {
    final etiqueta = _isotanqueRequerido(isotanque);
    return _rpcAccion('fn_combustible_asignar_inicial', 'la existencia inicial', {
      'p_id_tienda': idTienda,
      'p_id_producto': idProducto,
      'p_isotanque': etiqueta,
      'p_cantidad': cantidad,
      'p_nota': _textoOpcional(nota),
    });
  }

  // =========================================================================
  // Liquidación por isotanque (fase 7)
  // =========================================================================

  /// Cifras que escribiría `fn_fdi_crear_liquidacion_combustible`, sin escribir.
  ///
  /// Preview y liquidación comparten `_fdi_combustible_ventas_elegibles`, así
  /// que no pueden dar cifras distintas. El servidor ya resuelve
  /// `puede_liquidar` y `motivo_no_liquidable`: la UI solo los traduce.
  ///
  /// [modo] es el mismo filtro del motor global (`creacion` por defecto).
  static Future<CombustibleLiquidacionPreview> liquidacionPreview({
    required int idTienda,
    required int idProducto,
    required String isotanque,
    required DateTime desde,
    required DateTime hasta,
    String modo = 'creacion',
  }) async {
    final etiqueta = _isotanqueRequerido(isotanque);
    final mapa = await _rpcAccion(
      'fn_fdi_liquidacion_combustible_preview',
      'la liquidación',
      {
        'p_id_tienda': idTienda,
        'p_id_producto': idProducto,
        'p_isotanque': etiqueta,
        'p_desde': _fechaParametro(desde),
        'p_hasta': _fechaParametro(hasta),
        'p_modo': modo,
      },
    );
    return CombustibleLiquidacionPreview.fromJson(mapa);
  }

  /// Pagos de las ventas del preview, agrupados por medio y moneda.
  ///
  /// El preview no los devuelve y `p_detalle` los exige: el RPC rechaza una fila
  /// cuyo `(id_medio_pago, moneda)` no aparezca pagando alguna de esas órdenes.
  /// Se leen de `app_dat_pago_venta` con el mismo criterio del servidor
  /// (`SUM(monto)` y `SUM(COALESCE(monto_cup_equivalente, monto))`).
  static Future<List<CombustiblePagoMedio>> pagosLiquidacion({
    required Iterable<int> idsOperacion,
  }) async {
    final ids = idsOperacion.where((id) => id > 0).toSet().toList();
    if (ids.isEmpty) return const [];
    try {
      final respuestas = await Future.wait([
        _supabase
            .from('app_dat_pago_venta')
            .select('id_medio_pago, moneda, monto, monto_cup_equivalente')
            .inFilter('id_operacion_venta', ids),
        _supabase.from('app_nom_medio_pago').select('id, denominacion'),
      ]);
      final filas = (respuestas[0] as List).whereType<Map>();
      final medios = <int, String>{
        for (final fila in (respuestas[1] as List).whereType<Map>())
          _entero(fila['id']): _texto(fila['denominacion']),
      };
      return agruparPagosLiquidacionCombustible(
        filas.map((fila) => Map<String, dynamic>.from(fila)),
        medios: medios,
      );
    } on PostgrestException catch (e) {
      throw CombustibleException(
        mensajeErrorCombustible(e.message),
        codigo: codigoErrorCombustible(e.message),
      );
    } catch (e) {
      throw CombustibleException(mensajeErrorCombustible(e.toString()));
    }
  }

  /// Registra la liquidación de un isotanque y devuelve el `jsonb` del servidor.
  ///
  /// [detalle] sale de `construirDetalleLiquidacionCombustible`. La clave se
  /// crea UNA vez por diálogo (`FondoInversionService.newIdempotencyKey()`) y se
  /// reutiliza al reintentar: la misma clave devuelve `duplicada: true` con la
  /// liquidación original en vez de liquidar dos veces.
  static Future<CombustibleLiquidacionResultado> liquidarIsotanque({
    required int idTienda,
    required int idProducto,
    required String isotanque,
    required DateTime desde,
    required DateTime hasta,
    required int idCuentaDestino,
    required Object detalle,
    required String idempotencyKey,
    String modo = 'creacion',
    String? observacion,
    bool repartirIgual = false,
  }) async {
    final etiqueta = _isotanqueRequerido(isotanque);
    if (idempotencyKey.trim().isEmpty) {
      throw const CombustibleException(
        'La operación se envió sin su clave de seguridad. Cierra esta ventana y '
        'vuelve a intentarlo.',
        codigo: 'IDEMPOTENCY_KEY_REQUERIDA',
      );
    }
    final mapa = await _rpcAccion(
      'fn_fdi_crear_liquidacion_combustible',
      'la liquidación',
      {
        'p_id_tienda': idTienda,
        'p_id_producto': idProducto,
        'p_isotanque': etiqueta,
        'p_desde': _fechaParametro(desde),
        'p_hasta': _fechaParametro(hasta),
        'p_modo': modo,
        'p_id_cuenta_destino': idCuentaDestino,
        'p_detalle': detalle,
        'p_observacion': _textoOpcional(observacion),
        'p_idempotency_key': idempotencyKey,
        'p_repartir_igual': repartirIgual,
      },
    );
    return CombustibleLiquidacionResultado.fromJson(mapa);
  }

  // =========================================================================
  // Apoyo de los formularios
  // =========================================================================

  /// Zonas de almacén vivas de la tienda, para el selector de «Recibir más».
  ///
  /// Solo se leen para ofrecer una lista; la RPC vuelve a validar que la zona
  /// pertenezca a la tienda. Si el usuario no elige, el servidor usa la zona con
  /// más existencia del producto y, si no hay ninguna, la primera del almacén.
  static Future<List<UbicacionCombustible>> ubicaciones({
    required int idTienda,
  }) async {
    final response = await _supabase
        .from('app_dat_layout_almacen')
        .select('id, denominacion, app_dat_almacen!inner(denominacion, id_tienda)')
        .eq('app_dat_almacen.id_tienda', idTienda)
        .isFilter('deleted_at', null)
        .order('denominacion');
    final filas = (response as List).whereType<Map>();
    final ubicaciones = <UbicacionCombustible>[];
    for (final fila in filas) {
      final id = _entero(fila['id']);
      if (id <= 0) continue;
      final almacen = fila['app_dat_almacen'];
      ubicaciones.add(
        UbicacionCombustible(
          id: id,
          denominacion: _texto(fila['denominacion']),
          almacen: almacen is Map ? _texto(almacen['denominacion']) : '',
        ),
      );
    }
    return List.unmodifiable(ubicaciones);
  }

  /// Primera compra con pendiente de este producto, si hay alguna.
  ///
  /// Un combustible que llega por una compra ya emitida se recibe por el camino
  /// normal (`inventory_reception_screen.dart`), que cierra el vínculo y escribe
  /// la fila del isotanque. Se consulta al abrir «Recibir más» para ofrecer ese
  /// camino en vez de duplicarlo con una entrada libre.
  ///
  /// Es informativo: cualquier fallo devuelve `null` y el formulario libre sigue
  /// disponible. Se miran como mucho [maximoCompras] compras recepcionables.
  static Future<CompraPendienteCombustible?> compraPendienteDelProducto({
    required int idTienda,
    required int idProducto,
    int maximoCompras = 20,
  }) async {
    try {
      final compras = await CompraService().listar(idTienda: idTienda);
      const recepcionables = {'reservada', 'pagada', 'entrega_parcial'};
      var revisadas = 0;
      for (final compra in compras) {
        if (!recepcionables.contains(compra.estado)) continue;
        if (revisadas >= maximoCompras) break;
        revisadas++;
        final lineas = await CompraService().pendiente(compra.id);
        var pendiente = 0.0;
        String? isotanque;
        for (final linea in lineas) {
          if (linea.idProducto != idProducto || !linea.tienePendiente) continue;
          pendiente += linea.pendiente;
          isotanque ??= linea.isotanque;
        }
        if (pendiente > 0) {
          return CompraPendienteCombustible(
            idCompra: compra.id,
            numeroCompra: compra.numeroCompra,
            pendiente: pendiente,
            isotanque: isotanque,
          );
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// `yyyy-MM-dd`, que es lo que acepta PostgreSQL para un parámetro `date`.
  static String? _fechaParametro(DateTime? fecha) {
    if (fecha == null) return null;
    final y = fecha.year.toString().padLeft(4, '0');
    final m = fecha.month.toString().padLeft(2, '0');
    final d = fecha.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static Map<String, dynamic> _asMap(dynamic response, String operacion) {
    if (response is! Map) {
      throw CombustibleException(
        'Respuesta inesperada al consultar $operacion.',
        codigo: 'RESPUESTA_INESPERADA',
      );
    }
    return Map<String, dynamic>.from(response);
  }

  /// Ejecuta una RPC de escritura y traduce cualquier fallo a
  /// [CombustibleException] con un mensaje de cliente final.
  static Future<Map<String, dynamic>> _rpcAccion(
    String funcion,
    String operacion,
    Map<String, dynamic> params, {
    String unidad = unidadCombustiblePorDefecto,
  }) async {
    try {
      final response = await _supabase.rpc(funcion, params: params);
      return _asMap(response, operacion);
    } on CombustibleException {
      rethrow;
    } on PostgrestException catch (e) {
      throw CombustibleException(
        mensajeErrorCombustible(e.message, unidad: unidad),
        codigo: codigoErrorCombustible(e.message),
      );
    } catch (e) {
      throw CombustibleException(
        mensajeErrorCombustible(e.toString(), unidad: unidad),
      );
    }
  }

  static String _isotanqueRequerido(String isotanque) {
    final etiqueta = isotanque.trim();
    if (etiqueta.isEmpty) {
      throw const CombustibleException(
        'Indica el isotanque.',
        codigo: 'ISOTANQUE_REQUERIDO',
      );
    }
    return etiqueta;
  }

  static String? _textoOpcional(String? texto) {
    final limpio = (texto ?? '').trim();
    return limpio.isEmpty ? null : limpio;
  }

  static String _texto(Object? valor) => valor?.toString().trim() ?? '';

  static int _entero(Object? valor) {
    if (valor is num) return valor.toInt();
    if (valor is String) return int.tryParse(valor) ?? 0;
    return 0;
  }
}