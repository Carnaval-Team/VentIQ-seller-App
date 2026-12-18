import 'dart:async';

/// Caché en memoria con **fusión de peticiones en vuelo** (single-flight).
///
/// El problema que resuelve está medido: en una sesión de 6 minutos la app pidió
/// `app_dat_configuracion_tienda` 36 veces y `app_dat_caja_turno` 32, con 20
/// peticiones llegando duplicadas a menos de un segundo de su gemela. En 2G cada
/// viaje cuesta ~2 s, así que repetir la misma lectura no es "un poco de tráfico":
/// es tiempo del vendedor.
///
/// Dos llamadas simultáneas a la misma clave comparten el mismo `Future`; el
/// resultado se guarda durante [ttlPorDefecto] (o el TTL que pida cada lectura).
class SingleFlightCache {
  SingleFlightCache({this.ttlPorDefecto = const Duration(minutes: 5)});

  final Duration ttlPorDefecto;

  final Map<String, Future<Object?>> _enVuelo = <String, Future<Object?>>{};
  final Map<String, _Guardado> _guardado = <String, _Guardado>{};

  int _aciertos = 0;
  int _fusiones = 0;
  int _cargas = 0;

  /// Lecturas servidas desde memoria.
  int get aciertos => _aciertos;

  /// Llamadas que se sumaron a una petición ya en curso en vez de abrir otra.
  int get fusiones => _fusiones;

  /// Peticiones reales ejecutadas.
  int get cargas => _cargas;

  /// Devuelve el valor cacheado o lo carga.
  ///
  /// [fuerza] se salta la caché y la fusión: úsalo solo cuando el llamante sabe
  /// que el dato cambió (una escritura propia, un refresco explícito).
  Future<T> obtener<T>(
    String clave,
    Future<T> Function() cargar, {
    Duration? ttl,
    bool fuerza = false,
  }) {
    final Duration vida = ttl ?? ttlPorDefecto;

    if (!fuerza) {
      final _Guardado? guardado = _guardado[clave];
      if (guardado != null && guardado.vigente(vida)) {
        _aciertos++;
        return Future<T>.value(guardado.valor as T);
      }

      final Future<Object?>? enVuelo = _enVuelo[clave];
      if (enVuelo != null) {
        _fusiones++;
        return enVuelo.then((Object? valor) => valor as T);
      }
    }

    final Future<Object?> futuro = _ejecutar(clave, cargar);
    _enVuelo[clave] = futuro;
    return futuro.then((Object? valor) => valor as T);
  }

  Future<Object?> _ejecutar<T>(String clave, Future<T> Function() cargar) async {
    _cargas++;
    try {
      final T valor = await cargar();
      _guardado[clave] = _Guardado(valor, DateTime.now());
      return valor;
    } finally {
      // Un fallo no se guarda ni deja la clave bloqueada: el siguiente intento
      // vuelve a pedir. En 2G la mitad de los fallos son transitorios.
      _enVuelo.remove(clave);
    }
  }

  /// Tira una clave, o todo el contenido si no se indica ninguna.
  void invalidar([String? clave]) {
    if (clave == null) {
      _guardado.clear();
      return;
    }
    _guardado.remove(clave);
  }

  /// Tira todas las claves que empiecen por [prefijo].
  ///
  /// Sirve cuando la clave lleva ids (`turno_abierto:3:7`) y una escritura
  /// invalida el dato para cualquier combinación.
  void invalidarPrefijo(String prefijo) {
    _guardado.removeWhere((String clave, _Guardado _) => clave.startsWith(prefijo));
  }

  /// `true` si la clave está en memoria y vigente.
  bool tieneVigente(String clave, {Duration? ttl}) {
    final _Guardado? guardado = _guardado[clave];
    return guardado != null && guardado.vigente(ttl ?? ttlPorDefecto);
  }

  void limpiarMetricas() {
    _aciertos = 0;
    _fusiones = 0;
    _cargas = 0;
  }
}

class _Guardado {
  _Guardado(this.valor, this.cuando);

  final Object? valor;
  final DateTime cuando;

  bool vigente(Duration ttl) => DateTime.now().difference(cuando) < ttl;
}
