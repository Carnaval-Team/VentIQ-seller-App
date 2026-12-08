/// ============================================================================
///  Carga tolerante para la pantalla de Notificación a Clientes.
///
///  EL PROBLEMA QUE RESUELVE
///    `_reloadData` hacía `Future.wait` de cuatro consultas. Si el historial o
///    las etiquetas de destinatarios fallaban, se perdía TAMBIÉN la respuesta
///    buena de sesiones y programación: la pantalla entera acababa en un estado
///    de error con el texto crudo de la excepción. Y lo mismo al revés: un
///    timeout de red en la lectura de licencia se interpretaba como "esta tienda
///    no tiene licencia" y a un cliente que paga se le mostraba la pantalla de
///    venta.
///
///  CÓMO
///    Cada sección se carga aislada con [cargarSeccion]. El resultado es una
///    [WapiCarga] que contiene el valor o el fallo traducido a lenguaje de
///    negocio, nunca una excepción. La pantalla puede conservar los datos que ya
///    tenía y pintar sólo el hueco que falló, con su propio "Reintentar".
///
///  Este archivo no importa Flutter a propósito: los tests de traducción corren
///  sin binding de widgets y la UI decide los colores a partir de
///  [WapiFalloCarga.tipo].
/// ============================================================================
library;

/// Naturaleza del fallo, para que la UI elija icono y color.
enum WapiFallaTipo {
  /// No se llegó al servidor: sin red, DNS, timeout.
  conexion,

  /// El servidor respondió "no autorizado": sesión caducada o permisos.
  sesion,

  /// Falta una migración: la tabla o la columna no existe todavía.
  esquema,

  /// El servidor respondió con un error propio.
  servidor,

  /// Cualquier otra cosa.
  desconocido,
}

/// Sección de la pantalla que se estaba cargando. Sirve para no mezclar el
/// fallo del historial con el de la licencia en los logs y en la UI.
enum WapiSeccion {
  licencia,
  plan,
  bots,
  programacion,
  historial,
  destinos,
  agotado,
}

extension WapiSeccionEtiqueta on WapiSeccion {
  /// Nombre en lenguaje del cliente (no `snake_case`).
  String get etiqueta {
    switch (this) {
      case WapiSeccion.licencia:
        return 'tu licencia';
      case WapiSeccion.plan:
        return 'el plan del módulo';
      case WapiSeccion.bots:
        return 'tus bots';
      case WapiSeccion.programacion:
        return 'la difusión automática';
      case WapiSeccion.historial:
        return 'el historial de envíos';
      case WapiSeccion.destinos:
        return 'los nombres de los destinos';
      case WapiSeccion.agotado:
        return 'los avisos de agotado';
    }
  }
}

/// Fallo de una sección, ya traducido y listo para pintar.
class WapiFalloCarga {
  final WapiSeccion seccion;
  final WapiFallaTipo tipo;

  /// Titular corto: "No pudimos cargar el historial".
  final String titulo;

  /// Qué pasó, en una frase que el dueño de la tienda entiende.
  final String explicacion;

  /// Qué hacer. Null si no hay nada que el usuario pueda hacer.
  final String? queHacer;

  /// Texto técnico, para el desplegable "Detalle técnico".
  final String detalle;

  /// ¿Tiene sentido ofrecer "Reintentar"?
  final bool reintentable;

  const WapiFalloCarga({
    required this.seccion,
    required this.tipo,
    required this.titulo,
    required this.explicacion,
    this.queHacer,
    required this.detalle,
    this.reintentable = true,
  });

  @override
  String toString() =>
      'WapiFalloCarga(${seccion.name}, ${tipo.name}, $detalle)';
}

/// Resultado de cargar una sección: o el valor, o el fallo. Nunca ambos.
class WapiCarga<T> {
  final T? _valor;
  final WapiFalloCarga? _fallo;

  /// `ok` es explícito y no se deduce de `_fallo == null`: una sección puede
  /// cargar con éxito un valor nulo (`null` = "la tienda no tiene programación")
  /// y eso NO es un fallo.
  final bool _ok;

  const WapiCarga.ok(T valor)
      : _valor = valor,
        _fallo = null,
        _ok = true;

  const WapiCarga.fallo(WapiFalloCarga fallo)
      : _valor = null,
        _fallo = fallo,
        _ok = false;

  bool get ok => _ok;
  bool get fallo => !_ok;

  /// El valor cargado. Sólo válido si [ok]. Puede ser `null` cuando el tipo es
  /// nullable (p. ej. "no hay programación configurada").
  T? get valor => _ok ? _valor : null;

  /// Igual que [valor] pero falla si es nulo: para cuando la ausencia de dato
  /// sería un error de programación.
  T get valorRequerido {
    final v = valor;
    if (v == null) {
      throw StateError('WapiCarga.ok sin valor; usa `valor` si el tipo es nullable');
    }
    return v;
  }

  /// El fallo. Sólo válido si [fallo].
  WapiFalloCarga get error {
    final f = _fallo;
    if (f == null) {
      throw StateError('WapiCarga.ok no tiene fallo; comprueba `ok` antes');
    }
    return f;
  }

  /// Devuelve el valor nuevo si la carga fue bien; si falló, conserva el
  /// anterior para no borrar lo que el usuario ya estaba viendo.
  T? valorOSiFalla(T? anterior) => ok ? _valor : anterior;
}

/// Ejecuta [fn] y convierte cualquier excepción en un [WapiFalloCarga].
///
/// Nunca propaga: la pantalla no puede quedarse en blanco por una consulta.
Future<WapiCarga<T>> cargarSeccion<T>(
  WapiSeccion seccion,
  Future<T> Function() fn,
) async {
  try {
    return WapiCarga<T>.ok(await fn());
  } catch (e, st) {
    return WapiCarga<T>.fallo(traducirFallo(seccion, e, st));
  }
}

/// Traduce una excepción a un fallo accionable.
///
/// No depende de `dart:io` (rompería el build web) ni de la clase exacta de la
/// excepción de Supabase: se apoya en el texto y en el `runtimeType`, que es
/// estable entre versiones.
WapiFalloCarga traducirFallo(
  WapiSeccion seccion,
  Object error, [
  StackTrace? stack,
]) {
  final texto = error.toString();
  final bajo = texto.toLowerCase();
  final tipoNombre = error.runtimeType.toString();
  final etiqueta = seccion.etiqueta;

  // ── Sesión caducada / permisos ────────────────────────────────────────
  if (bajo.contains('jwt') ||
      bajo.contains('401') ||
      bajo.contains('403') ||
      bajo.contains('unauthorized') ||
      bajo.contains('no autorizado') ||
      bajo.contains('permission denied') ||
      bajo.contains('row-level security')) {
    return WapiFalloCarga(
      seccion: seccion,
      tipo: WapiFallaTipo.sesion,
      titulo: 'Tu sesión ya no es válida',
      explicacion:
          'No pudimos leer $etiqueta porque la sesión de la app caducó. '
          'Tus datos siguen guardados: no se ha perdido nada.',
      queHacer: 'Vuelve a iniciar sesión y abre esta pantalla otra vez.',
      detalle: texto,
      reintentable: false,
    );
  }

  // ── Falta una migración (tabla/columna inexistente) ───────────────────
  if (bajo.contains('42p01') ||
      bajo.contains('42703') ||
      bajo.contains('pgrst204') ||
      bajo.contains('pgrst205') ||
      bajo.contains('does not exist') ||
      bajo.contains('schema cache')) {
    return WapiFalloCarga(
      seccion: seccion,
      tipo: WapiFallaTipo.esquema,
      titulo: 'Falta una actualización en el servidor',
      explicacion:
          'La base de datos todavía no tiene lo necesario para $etiqueta. '
          'El resto de la pantalla sigue funcionando.',
      queHacer: 'Avisa a soporte con el detalle técnico de abajo.',
      detalle: texto,
      reintentable: false,
    );
  }

  // ── Red / timeout ─────────────────────────────────────────────────────
  if (tipoNombre.contains('Socket') ||
      tipoNombre.contains('Client') ||
      tipoNombre.contains('Timeout') ||
      bajo.contains('timeout') ||
      bajo.contains('timed out') ||
      bajo.contains('socket') ||
      bajo.contains('failed host lookup') ||
      bajo.contains('connection refused') ||
      bajo.contains('connection closed') ||
      bajo.contains('network') ||
      bajo.contains('xmlhttprequest')) {
    return WapiFalloCarga(
      seccion: seccion,
      tipo: WapiFallaTipo.conexion,
      titulo: 'No pudimos conectar',
      explicacion:
          'Revisa tu conexión a internet. Lo que ya estaba cargado se queda en '
          'pantalla y lo que hay en el servidor no se pierde.',
      queHacer: 'Comprueba la conexión y vuelve a intentarlo.',
      detalle: texto,
    );
  }

  // ── Cualquier error del servidor ──────────────────────────────────────
  if (tipoNombre.contains('Postgrest') || bajo.contains('postgrest')) {
    return WapiFalloCarga(
      seccion: seccion,
      tipo: WapiFallaTipo.servidor,
      titulo: 'El servidor devolvió un error',
      explicacion:
          'No pudimos leer $etiqueta. Suele ser pasajero; volver a intentarlo '
          'normalmente lo resuelve.',
      queHacer: 'Reintenta. Si se repite, copia el detalle técnico y avisa a soporte.',
      detalle: texto,
    );
  }

  return WapiFalloCarga(
    seccion: seccion,
    tipo: WapiFallaTipo.desconocido,
    titulo: 'No pudimos cargar $etiqueta',
    explicacion:
        'Ocurrió un problema al leer los datos. El resto de la pantalla sigue '
        'disponible.',
    queHacer: 'Reintenta. Si sigue igual, avisa a soporte con el detalle.',
    detalle: texto,
  );
}

/// Acumulador de fallos, para que la pantalla decida si muestra una tira de
/// avisos o un estado de error completo.
class WapiFallosCarga {
  final List<WapiFalloCarga> _fallos = [];

  void agregar(WapiFalloCarga? f) {
    if (f != null) _fallos.add(f);
  }

  void agregarCarga<T>(WapiCarga<T> c) {
    if (c.fallo) _fallos.add(c.error);
  }

  void limpiar() => _fallos.clear();

  bool get hayFallos => _fallos.isNotEmpty;
  int get cantidad => _fallos.length;
  List<WapiFalloCarga> get todos => List.unmodifiable(_fallos);

  /// ¿Falló TODO lo que se intentó cargar? En ese caso la pantalla no tiene
  /// nada que enseñar y conviene el estado de error grande.
  bool get todoFallo => _fallos.isNotEmpty && _total == _fallos.length;

  int _total = 0;

  /// Marca cuántas secciones se intentaron; llamar antes de agregar.
  void empezar(int total) {
    _total = total;
    _fallos.clear();
  }

  /// Fallo más relevante para el titular del estado de error: primero
  /// conexión, luego sesión, y si no, el primero que haya.
  WapiFalloCarga? get principal {
    if (_fallos.isEmpty) return null;
    for (final tipo in [
      WapiFallaTipo.conexion,
      WapiFallaTipo.sesion,
      WapiFallaTipo.esquema,
      WapiFallaTipo.servidor,
      WapiFallaTipo.desconocido,
    ]) {
      for (final f in _fallos) {
        if (f.tipo == tipo) return f;
      }
    }
    return _fallos.first;
  }
}
