// Servicio del catálogo de la difusión.
//
// Fuente única: `fn_wapi_catalogo_tienda` (fase 1 del plan
// `docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md`), que devuelve
// los productos vendibles de una tienda y un alcance (toda la tienda / almacén /
// ubicación) con precio vigente, promo resuelta, cantidad del alcance y
// `total_count`.
//
// El cliente Supabase es inyectable para poder probar el parseo y el saneo de
// parámetros sin red. Las pruebas NO tocan la red: solo usan las funciones
// puras (`construirParamsCatalogo`, `parsearRespuesta`, `wapiLimitePagina`).

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/wapi_catalogo_producto.dart';

/// D9 · A partir de este número de productos se pide confirmación: una difusión
/// tan grande tarda mucho y aumenta el riesgo de bloqueo de WhatsApp.
const int kAvisoProductosDifusion = 150;

/// D9 · Tope duro de productos por difusión. Es una regla de cliente (el
/// backend no la impone): por encima de este número la difusión se bloquea y se
/// pide acotar el alcance.
const int kMaxProductosDifusion = 300;

/// Tamaño máximo de página que acepta la RPC (`p_limite` se sanea a [1..200]).
const int kWapiCatalogoLimiteMax = 200;

/// Almacén de la tienda, para el desplegable de alcance.
class WapiCatalogoAlmacen {
  final int id;
  final String denominacion;

  const WapiCatalogoAlmacen({required this.id, this.denominacion = ''});
}

/// Ubicación (zona) de un almacén, para el desplegable de alcance.
class WapiCatalogoUbicacion {
  final int id;
  final int? idAlmacen;
  final String denominacion;

  const WapiCatalogoUbicacion({
    required this.id,
    this.idAlmacen,
    this.denominacion = '',
  });
}

/// Una página del catálogo: filas + total exacto de la consulta.
class WapiCatalogoResultado {
  final List<WapiCatalogoProducto> items;

  /// `total_count` de la RPC (mismo valor en todas las filas de la página).
  final int totalCount;

  const WapiCatalogoResultado({
    this.items = const <WapiCatalogoProducto>[],
    this.totalCount = 0,
  });

  bool get vacio => items.isEmpty;
}

/// Sanea el tamaño de página que se le pide a la RPC. Lo usa `resolverIds`
/// para no pedir más de lo que el servidor acepta.
int wapiLimitePagina(int restante) {
  if (restante < 1) return 1;
  if (restante > kWapiCatalogoLimiteMax) return kWapiCatalogoLimiteMax;
  return restante;
}

/// Construye los parámetros de `fn_wapi_catalogo_tienda` para el modo listado.
///
/// Es una función pura a propósito: el saneo (búsqueda vacía → `null`, límite
/// en rango, offset no negativo) se prueba sin red y no depende del cliente.
Map<String, dynamic> construirParamsCatalogo({
  required int idTienda,
  int? idAlmacen,
  int? idUbicacion,
  List<int>? ids,
  String? busqueda,
  int? idCategoria,
  bool soloDisponibles = false,
  bool soloConImagen = false,
  int limite = 20,
  int offset = 0,
}) {
  final q = busqueda?.trim();
  final listaIds = (ids == null || ids.isEmpty) ? null : List<int>.from(ids);
  return <String, dynamic>{
    'p_id_tienda': idTienda,
    'p_id_almacen': idAlmacen,
    'p_id_ubicacion': idUbicacion,
    'p_ids': listaIds,
    'p_busqueda': (q == null || q.isEmpty) ? null : q,
    'p_id_categoria': idCategoria,
    'p_solo_disponibles': soloDisponibles,
    'p_solo_con_imagen': soloConImagen,
    'p_limite': limite < 1
        ? 1
        : (limite > kWapiCatalogoLimiteMax ? kWapiCatalogoLimiteMax : limite),
    'p_offset': offset < 0 ? 0 : offset,
  };
}

class WapiCatalogoService {
  /// Si se pasa un cliente, se usa ese (pruebas con dobles); si no, el de la
  /// app. El `getter` es perezoso: construir el servicio no toca Supabase, así
  /// que los tests pueden usar las funciones puras sin inicializar la app.
  WapiCatalogoService({SupabaseClient? supabase}) : _cliente = supabase;

  final SupabaseClient? _cliente;

  SupabaseClient get _sb => _cliente ?? Supabase.instance.client;

  /// Página de productos vendibles del alcance.
  ///
  /// [soloDisponibles] se deja en `false` desde el selector: el filtro de stock
  /// es visual/preferencia y quien vuelve a filtrar de verdad es el envío. El
  /// selector sí manda [soloConImagen] porque WAPI necesita una URL pública.
  Future<WapiCatalogoResultado> listar({
    required int idTienda,
    int? idAlmacen,
    int? idUbicacion,
    String? busqueda,
    bool soloDisponibles = false,
    bool soloConImagen = false,
    int limit = 20,
    int offset = 0,
    int? idCategoria,
  }) async {
    final res = await _sb.rpc(
      'fn_wapi_catalogo_tienda',
      params: construirParamsCatalogo(
        idTienda: idTienda,
        idAlmacen: idAlmacen,
        idUbicacion: idUbicacion,
        busqueda: busqueda,
        idCategoria: idCategoria,
        soloDisponibles: soloDisponibles,
        soloConImagen: soloConImagen,
        limite: limit,
        offset: offset,
      ),
    );
    return parsearRespuesta(res);
  }

  /// IDs seleccionables del alcance para el botón "Seleccionar todo (N)".
  ///
  /// La RPC sanea `p_limite` a 200, así que se pagina hasta juntar [maxIds]
  /// ids (o agotar `total_count`). Solo se devuelven productos publicables
  /// (con imagen, nombre y precio vigente), que es lo que la tarjeta permite
  /// marcar de forma individual. El llamador aplica los topes D9 sobre el
  /// resultado con `wapiEvaluarTope`.
  Future<List<int>> resolverIds({
    required int idTienda,
    int? idAlmacen,
    int? idUbicacion,
    String? busqueda,
    int? idCategoria,
    bool soloConImagen = true,
    bool soloDisponibles = false,
    int maxIds = kMaxProductosDifusion + 1,
  }) async {
    final tope = maxIds < 1 ? 1 : maxIds;
    final ids = <int>[];
    final vistos = <int>{};
    var offset = 0;
    while (ids.length < tope) {
      final limite = wapiLimitePagina(tope - ids.length);
      final pagina = await listar(
        idTienda: idTienda,
        idAlmacen: idAlmacen,
        idUbicacion: idUbicacion,
        busqueda: busqueda,
        idCategoria: idCategoria,
        soloDisponibles: soloDisponibles,
        soloConImagen: soloConImagen,
        limit: limite,
        offset: offset,
      );
      if (pagina.items.isEmpty) break;
      for (final p in pagina.items) {
        if (p.publicable && vistos.add(p.idProducto)) ids.add(p.idProducto);
        if (ids.length >= tope) break;
      }
      // El offset avanza por filas del servidor, no por ids publicables: si no,
      // se saltarían productos y el total no cuadraría.
      offset += pagina.items.length;
      if (pagina.items.length < limite) break;
      if (pagina.totalCount > 0 && offset >= pagina.totalCount) break;
    }
    return ids;
  }

  /// Almacenes vivos de la tienda, para el desplegable de alcance.
  Future<List<WapiCatalogoAlmacen>> almacenes(int idTienda) async {
    final rows = await _sb
        .from('app_dat_almacen')
        .select('id, denominacion')
        .eq('id_tienda', idTienda)
        .isFilter('deleted_at', null)
        .order('denominacion');
    final salida = <WapiCatalogoAlmacen>[];
    for (final r in (rows as List)) {
      if (r is! Map) continue;
      final id = r['id'];
      if (id is! num) continue;
      salida.add(WapiCatalogoAlmacen(
        id: id.toInt(),
        denominacion: (r['denominacion'] ?? '').toString(),
      ));
    }
    return salida;
  }

  /// Ubicaciones (zonas) vivas de un almacén.
  Future<List<WapiCatalogoUbicacion>> ubicaciones(int idAlmacen) async {
    final rows = await _sb
        .from('app_dat_layout_almacen')
        .select('id, id_almacen, denominacion')
        .eq('id_almacen', idAlmacen)
        .isFilter('deleted_at', null)
        .order('denominacion');
    final salida = <WapiCatalogoUbicacion>[];
    for (final r in (rows as List)) {
      if (r is! Map) continue;
      final id = r['id'];
      if (id is! num) continue;
      final idAlmacenFila = r['id_almacen'];
      salida.add(WapiCatalogoUbicacion(
        id: id.toInt(),
        idAlmacen: idAlmacenFila is num ? idAlmacenFila.toInt() : null,
        denominacion: (r['denominacion'] ?? '').toString(),
      ));
    }
    return salida;
  }

  /// Texto para la UI: "Toda la tienda", "Almacén X" o "Almacén X › Zona Y".
  ///
  /// Los nombres son una comodidad: si la lectura falla, devuelve el id en vez
  /// de romper el envío ni suponer un alcance distinto.
  Future<String> describirAlcance({
    required int idTienda,
    int? idAlmacen,
    int? idUbicacion,
  }) async {
    if (idAlmacen == null) return 'Toda la tienda';
    var texto = 'Almacén #$idAlmacen';
    try {
      final listaAlmacenes = await almacenes(idTienda);
      final match =
          listaAlmacenes.where((a) => a.id == idAlmacen).toList(growable: false);
      if (match.isNotEmpty && match.first.denominacion.isNotEmpty) {
        texto = 'Almacén ${match.first.denominacion}';
      }
      if (idUbicacion != null) {
        var ubicacion = 'Ubicación #$idUbicacion';
        final listaUbicaciones = await ubicaciones(idAlmacen);
        final matchUbicacion = listaUbicaciones
            .where((u) => u.id == idUbicacion)
            .toList(growable: false);
        if (matchUbicacion.isNotEmpty &&
            matchUbicacion.first.denominacion.isNotEmpty) {
          ubicacion = matchUbicacion.first.denominacion;
        }
        texto = '$texto › $ubicacion';
      }
    } catch (_) {
      // Sin nombres: el id sigue identificando el alcance.
    }
    return texto;
  }

  /// Convierte la respuesta de la RPC en una página tipada.
  ///
  /// `total_count` viene repetido en cada fila (la RPC usa `count(*) over()`);
  /// si no viene, el total es el de las filas recibidas, nunca un número
  /// inventado.
  static WapiCatalogoResultado parsearRespuesta(Object? response) {
    if (response is! List) {
      return const WapiCatalogoResultado();
    }
    final items = <WapiCatalogoProducto>[];
    for (final f in response) {
      if (f is! Map) continue;
      items.add(
        WapiCatalogoProducto.fromJson(Map<String, dynamic>.from(f)),
      );
    }
    final totalFila = items.isEmpty ? 0 : items.first.totalCount;
    final total = totalFila < items.length ? items.length : totalFila;
    return WapiCatalogoResultado(items: items, totalCount: total);
  }
}
