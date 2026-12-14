import 'dart:typed_data';

import 'package:excel/excel.dart';

import '../models/price_list.dart';
import '../utils/price_list_calculos.dart';
import 'excel_import_service.dart';
import 'price_list_service.dart';

/// Columna de una fila del archivo de importación, tal cual viene del Excel.
class PriceListImportFilaCruda {
  /// Número de fila del Excel (1 = primera fila, como lo ve quien edita).
  final int fila;
  final String idTexto;
  final String usdTexto;

  const PriceListImportFilaCruda({
    required this.fila,
    required this.idTexto,
    required this.usdTexto,
  });
}

/// Lectura del archivo: filas crudas y, si no hay cabecera, el motivo.
class PriceListImportLectura {
  final List<PriceListImportFilaCruda> filas;
  final String? error;

  const PriceListImportLectura({this.filas = const [], this.error});

  bool get hayError => error != null;
}

/// Fila válida de la importación (alta o cambio de USD).
class PriceListImportFila {
  final int fila;
  final int idProducto;
  final String nombre;
  final String sku;
  final double usd;

  /// USD actual en la lista; `null` = es un alta.
  final double? usdAnterior;

  const PriceListImportFila({
    required this.fila,
    required this.idProducto,
    required this.nombre,
    required this.sku,
    required this.usd,
    this.usdAnterior,
  });

  bool get esAlta => usdAnterior == null;

  bool get cambia => usdAnterior != null && (usdAnterior! - usd).abs() > 0.000001;
}

/// Error de una fila: no bloquea al resto del archivo.
class PriceListImportError {
  final int? fila;
  final String motivo;
  final String? idTexto;

  const PriceListImportError({this.fila, required this.motivo, this.idTexto});

  String get filaTexto => fila == null ? '' : 'Fila $fila';
}

/// Vista previa de la importación: altas, cambios y errores por fila.
class PriceListImportPreview {
  final String nombreArchivo;

  /// Altas y cambios que se enviarán a la RPC al confirmar.
  final List<PriceListImportFila> validas;
  final List<PriceListImportError> errores;

  /// Filas con el mismo USD que ya tiene la lista: no se envían.
  final int sinCambios;

  /// Error global del archivo (cabecera ausente, hoja vacía…).
  final String? error;

  const PriceListImportPreview({
    required this.nombreArchivo,
    this.validas = const [],
    this.errores = const [],
    this.sinCambios = 0,
    this.error,
  });

  List<PriceListImportFila> get altas =>
      validas.where((fila) => fila.esAlta).toList(growable: false);

  List<PriceListImportFila> get cambios =>
      validas.where((fila) => !fila.esAlta).toList(growable: false);

  bool get puedeConfirmar => error == null && validas.isNotEmpty;

  int get totalFilas =>
      validas.length + errores.length + sinCambios;
}

/// Resultado de confirmar la importación.
class PriceListImportConfirmacion {
  final int altas;
  final int cambios;
  final int lotes;

  const PriceListImportConfirmacion({
    required this.altas,
    required this.cambios,
    required this.lotes,
  });

  int get total => altas + cambios;
}

/// Importación y exportación Excel de listas de precios (contrato §6, D28).
///
/// Columnas: `id_producto, sku, nombre, precio_usd, precio_cup_referencia`.
/// Al importar se leen **solo** `id_producto` y `precio_usd`: el SKU no es un
/// identificador y las demás columnas son informativas.
class PriceListExcelService {
  static const String columnaId = 'id_producto';
  static const String columnaSku = 'sku';
  static const String columnaNombre = 'nombre';
  static const String columnaUsd = 'precio_usd';
  static const String columnaCup = 'precio_cup_referencia';

  /// Tope de filas por lote enviado a la RPC.
  static const int tamanoLote = 50;

  // ==================== EXPORTACIÓN ====================

  /// Filas de la exportación de una lista, con el CUP de referencia.
  ///
  /// El CUP es informativo: se exporta el del servidor si ya viene y, si no,
  /// se calcula con la tasa/método de la tienda. Sin tasa queda vacío (D15).
  static List<Map<String, dynamic>> filasExportacion({
    required List<PriceListItem> items,
    required double? tasa,
    required String metodo,
  }) {
    return [
      for (final item in items)
        <String, dynamic>{
          columnaId: item.idProducto,
          columnaSku: item.sku,
          columnaNombre: item.nombre,
          columnaUsd: item.usd,
          columnaCup:
              item.cup ??
              cupListaReferencia(usd: item.usd, tasa: tasa, metodo: metodo),
        },
    ];
  }

  // ==================== LECTURA DEL ARCHIVO ====================

  /// Normaliza un encabezado: minúsculas, sin acentos y solo alfanumérico.
  static String _normalizarEncabezado(String? valor) {
    if (valor == null) return '';
    const acentos = {
      'á': 'a',
      'é': 'e',
      'í': 'i',
      'ó': 'o',
      'ú': 'u',
      'ü': 'u',
      'ñ': 'n',
    };
    var texto = valor.toLowerCase().trim();
    acentos.forEach((con, sin) => texto = texto.replaceAll(con, sin));
    return texto.replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  /// Lee las columnas `id_producto` y `precio_usd` de la primera hoja.
  ///
  /// No toca la base de datos: la clasificación (alta/cambio/error) se hace
  /// después con [clasificar].
  static PriceListImportLectura leer(Uint8List bytes) {
    if (bytes.isEmpty) {
      return const PriceListImportLectura(
        error: 'El archivo está vacío.',
      );
    }
    final Excel excel;
    try {
      excel = ExcelImportService.decodificarExcelTolerante(bytes);
    } catch (error) {
      return PriceListImportLectura(
        error: 'No se pudo leer el archivo Excel: $error',
      );
    }
    if (excel.tables.isEmpty) {
      return const PriceListImportLectura(
        error: 'El archivo no contiene hojas de cálculo.',
      );
    }
    final hoja = excel.tables[excel.tables.keys.first]!;
    if (hoja.rows.isEmpty) {
      return const PriceListImportLectura(error: 'La hoja está vacía.');
    }

    var indiceCabecera = -1;
    var columnaId = -1;
    var columnaUsd = -1;
    final limite = hoja.rows.length < 10 ? hoja.rows.length : 10;
    for (var i = 0; i < limite; i++) {
      final fila = hoja.rows[i];
      final encabezados = [
        for (final celda in fila)
          _normalizarEncabezado(ExcelImportService.valorCeldaTexto(celda)),
      ];
      final id = encabezados.indexOf('idproducto');
      final usd = encabezados.indexOf('preciousd');
      if (id >= 0 && usd >= 0) {
        indiceCabecera = i;
        columnaId = id;
        columnaUsd = usd;
        break;
      }
    }
    if (indiceCabecera < 0) {
      return const PriceListImportLectura(
        error:
            'No se encontraron las columnas "id_producto" y "precio_usd". '
            'Descarga la plantilla desde la lista para usar el formato correcto.',
      );
    }

    final filas = <PriceListImportFilaCruda>[];
    for (var i = indiceCabecera + 1; i < hoja.rows.length; i++) {
      final fila = hoja.rows[i];
      final idTexto = _textoDeCelda(fila, columnaId);
      final usdTexto = _textoDeCelda(fila, columnaUsd);
      if (idTexto.isEmpty && usdTexto.isEmpty) continue; // fila vacía
      filas.add(
        PriceListImportFilaCruda(
          fila: i + 1,
          idTexto: idTexto,
          usdTexto: usdTexto,
        ),
      );
    }
    if (filas.isEmpty) {
      return const PriceListImportLectura(
        error: 'El archivo no tiene filas de productos debajo de la cabecera.',
      );
    }
    return PriceListImportLectura(filas: filas);
  }

  static String _textoDeCelda(List<Data?> fila, int columna) {
    if (columna < 0 || columna >= fila.length) return '';
    final texto = ExcelImportService.valorCeldaTexto(fila[columna]);
    return texto?.trim() ?? '';
  }

  // ==================== CLASIFICACIÓN (sin red) ====================

  /// Clasifica las filas leídas en altas, cambios y errores.
  ///
  /// [productos] es el resultado de [PriceListService.productosPorIds] y
  /// [usdEnLista] el USD que ya tiene la lista para esos ids.
  static PriceListImportPreview clasificar({
    required String nombreArchivo,
    required List<PriceListImportFilaCruda> filas,
    required Map<int, Map<String, dynamic>> productos,
    required Map<int, double> usdEnLista,
    required int idTienda,
  }) {
    final validas = <PriceListImportFila>[];
    final errores = <PriceListImportError>[];
    final vistos = <int>{};
    var sinCambios = 0;

    for (final fila in filas) {
      PriceListImportError error(String motivo) => PriceListImportError(
        fila: fila.fila,
        motivo: motivo,
        idTexto: fila.idTexto.isEmpty ? null : fila.idTexto,
      );

      final idProducto = int.tryParse(fila.idTexto);
      if (fila.idTexto.isEmpty) {
        errores.add(error('El id_producto está vacío.'));
        continue;
      }
      if (idProducto == null) {
        errores.add(error('El id_producto no es un número entero.'));
        continue;
      }
      if (!vistos.add(idProducto)) {
        errores.add(error('Este id_producto está repetido en el archivo.'));
        continue;
      }

      final producto = productos[idProducto];
      if (producto == null) {
        errores.add(error('El id_producto no existe.'));
        continue;
      }
      if (_int(producto['id_tienda']) != idTienda) {
        errores.add(error('El producto es de otra tienda.'));
        continue;
      }
      if (producto['deleted_at'] != null) {
        errores.add(error('El producto está borrado.'));
        continue;
      }

      if (fila.usdTexto.isEmpty) {
        errores.add(error('El precio_usd está vacío.'));
        continue;
      }
      final usd = double.tryParse(fila.usdTexto.replaceAll(',', '.'));
      if (usd == null || usd.isNaN || usd.isInfinite) {
        errores.add(error('El precio_usd no es un número.'));
        continue;
      }
      if (usd <= 0) {
        errores.add(error('El precio_usd debe ser mayor que 0.'));
        continue;
      }

      final anterior = usdEnLista[idProducto];
      if (anterior != null && (anterior - usd).abs() <= 0.000001) {
        sinCambios++;
        continue;
      }
      validas.add(
        PriceListImportFila(
          fila: fila.fila,
          idProducto: idProducto,
          nombre: (producto['denominacion'] ?? 'Producto sin nombre').toString(),
          sku: (producto['sku'] ?? '').toString(),
          usd: redondear2(usd),
          usdAnterior: anterior,
        ),
      );
    }

    return PriceListImportPreview(
      nombreArchivo: nombreArchivo,
      validas: List.unmodifiable(validas),
      errores: List.unmodifiable(errores),
      sinCambios: sinCambios,
    );
  }

  static int _int(Object? valor) {
    if (valor is int) return valor;
    if (valor is num) return valor.toInt();
    return int.tryParse('$valor') ?? 0;
  }

  // ==================== IMPORTACIÓN (con red) ====================

  /// Lee el archivo y lo contrasta con la tienda y con la lista.
  static Future<PriceListImportPreview> analizar({
    required Uint8List bytes,
    required String nombreArchivo,
    required int idLista,
    required int idTienda,
  }) async {
    final lectura = leer(bytes);
    if (lectura.hayError) {
      return PriceListImportPreview(
        nombreArchivo: nombreArchivo,
        error: lectura.error,
      );
    }
    final ids = <int>[
      for (final fila in lectura.filas)
        if (int.tryParse(fila.idTexto) != null) int.parse(fila.idTexto),
    ];
    final productos = await PriceListService.productosPorIds(ids);
    final usdEnLista = await PriceListService.usdEnLista(idLista, ids);
    return clasificar(
      nombreArchivo: nombreArchivo,
      filas: lectura.filas,
      productos: productos,
      usdEnLista: usdEnLista,
      idTienda: idTienda,
    );
  }

  /// Envía las filas válidas a `fn_lista_precio_items_guardar` por lotes, con
  /// `p_origen = 'importar'` y un `client_uuid` por lote.
  static Future<PriceListImportConfirmacion> confirmar({
    required int idLista,
    required PriceListImportPreview preview,
  }) async {
    final filas = preview.validas;
    var altas = 0;
    var cambios = 0;
    var lotes = 0;
    for (var i = 0; i < filas.length; i += tamanoLote) {
      final fin = i + tamanoLote < filas.length ? i + tamanoLote : filas.length;
      final lote = filas.sublist(i, fin);
      if (lote.isEmpty) continue;
      final resultado = await PriceListService.guardarItems(
        idLista,
        [
          for (final fila in lote)
            PriceListItemPatch(idProducto: fila.idProducto, usd: fila.usd),
        ],
        origen: 'importar',
        clientUuid: PriceListService.nuevoClientUuid(),
      );
      altas += resultado.altas;
      cambios += resultado.cambios;
      lotes++;
    }
    return PriceListImportConfirmacion(
      altas: altas,
      cambios: cambios,
      lotes: lotes,
    );
  }
}
