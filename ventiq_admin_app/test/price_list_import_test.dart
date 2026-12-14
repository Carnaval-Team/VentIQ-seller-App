// Parser y clasificación de la importación Excel de listas de precios (D28).
//
// Reproduce el caso A1 del plan: 1 alta, 1 cambio y 6 errores, sin bloquear el
// resto de filas. También A1b (el SKU del archivo se ignora y se muestra el
// nombre real del producto) y el formato de la exportación.
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/price_list.dart';
import 'package:ventiq_admin_app/services/price_list_excel_service.dart';

Uint8List _libro(List<List<CellValue?>> filas) {
  final book = Excel.createExcel();
  final hoja = book[book.getDefaultSheet()!];
  for (final fila in filas) {
    hoja.appendRow(fila);
  }
  final encoded = book.encode();
  return Uint8List.fromList(encoded!);
}

List<CellValue?> _fila(
  Object? id,
  Object? sku,
  Object? nombre,
  Object? usd, [
  Object? cup,
]) {
  CellValue? celda(Object? valor) {
    if (valor == null) return TextCellValue('');
    if (valor is int) return IntCellValue(valor);
    if (valor is double) return DoubleCellValue(valor);
    return TextCellValue('$valor');
  }

  return [celda(id), celda(sku), celda(nombre), celda(usd), celda(cup)];
}

const int _tienda = 7;

/// Productos de la tienda 7 (el 103 es de otra tienda y el 104 está borrado).
final Map<int, Map<String, dynamic>> _productos = {
  101: {
    'id': 101,
    'denominacion': 'Agua 500 ml',
    'sku': 'AGUA-500',
    'id_tienda': _tienda,
    'deleted_at': null,
  },
  102: {
    'id': 102,
    'denominacion': 'Refresco cola',
    'sku': 'REF-COLA',
    'id_tienda': _tienda,
    'deleted_at': null,
  },
  103: {
    'id': 103,
    'denominacion': 'De otra tienda',
    'sku': 'AJENA',
    'id_tienda': 9,
    'deleted_at': null,
  },
  104: {
    'id': 104,
    'denominacion': 'Producto borrado',
    'sku': 'BORRADO',
    'id_tienda': _tienda,
    'deleted_at': '2026-01-01T00:00:00',
  },
  105: {
    'id': 105,
    'denominacion': 'Sin USD válido',
    'sku': 'CERO',
    'id_tienda': _tienda,
    'deleted_at': null,
  },
};

PriceListImportPreview _clasificar(List<List<CellValue?>> filas) {
  final lectura = PriceListExcelService.leer(_libro(filas));
  expect(lectura.error, isNull, reason: lectura.error);
  return PriceListExcelService.clasificar(
    nombreArchivo: 'lista.xlsx',
    filas: lectura.filas,
    productos: _productos,
    usdEnLista: const {102: 4.0},
    idTienda: _tienda,
  );
}

void main() {
  test('A1: 1 alta, 1 cambio y 6 errores por fila', () {
    final preview = _clasificar([
      _fila('id_producto', 'sku', 'nombre', 'precio_usd', 'precio_cup_referencia'),
      _fila(101, 'AGUA-500', 'Agua 500 ml', 4, 1600), // alta
      _fila(102, 'REF-COLA', 'Refresco cola', 3.5), // cambio 4 -> 3.5
      _fila(99999, 'X', 'No existe', 2), // inexistente
      _fila(103, 'AJENA', 'De otra tienda', 2), // otra tienda
      _fila(104, 'BORRADO', 'Producto borrado', 2), // borrado
      _fila(101, 'AGUA-500', 'Repetido', 5), // repetido en el archivo
      _fila('abc', 'X', 'Id no entero', 2), // id no entero
      _fila(105, 'CERO', 'Sin USD válido', 0), // USD <= 0
    ]);

    expect(preview.error, isNull);
    expect(preview.altas, hasLength(1));
    expect(preview.altas.single.idProducto, 101);
    expect(preview.altas.single.usd, 4);
    expect(preview.cambios, hasLength(1));
    expect(preview.cambios.single.idProducto, 102);
    expect(preview.cambios.single.usdAnterior, 4);
    expect(preview.cambios.single.usd, 3.5);
    expect(preview.errores, hasLength(6));
    expect(preview.puedeConfirmar, isTrue);

    final motivos = preview.errores.map((error) => error.motivo).join(' | ');
    expect(motivos, contains('no existe'));
    expect(motivos, contains('otra tienda'));
    expect(motivos, contains('borrado'));
    expect(motivos, contains('repetido'));
    expect(motivos, contains('no es un número entero'));
    expect(motivos, contains('mayor que 0'));
  });

  test('A1b: manda el id; el SKU del archivo se ignora', () {
    final preview = _clasificar([
      _fila('id_producto', 'sku', 'nombre', 'precio_usd'),
      // SKU y nombre del archivo no coinciden con el producto real del id 101.
      _fila(101, 'SKU-EQUIVOCADO', 'Otro nombre', 6),
    ]);
    expect(preview.validas, hasLength(1));
    expect(preview.validas.single.sku, 'AGUA-500');
    expect(preview.validas.single.nombre, 'Agua 500 ml');
  });

  test('la cabecera se encuentra aunque haya filas de título encima', () {
    final lectura = PriceListExcelService.leer(
      _libro([
        [TextCellValue('Lista de precios - TPV mostrador')],
        [TextCellValue('Generado el 2026-12-10')],
        [],
        _fila('ID PRODUCTO', 'SKU', 'NOMBRE', 'PRECIO_USD'),
        _fila(101, 'AGUA-500', 'Agua 500 ml', 4),
      ]),
    );
    expect(lectura.error, isNull);
    expect(lectura.filas, hasLength(1));
    expect(lectura.filas.single.idTexto, '101');
    expect(lectura.filas.single.usdTexto, '4');
  });

  test('sin las columnas del contrato se devuelve un error de archivo', () {
    final lectura = PriceListExcelService.leer(
      _libro([
        _fila('producto', 'precio', 'otra', 'cosa'),
        _fila(1, 2, 3, 4),
      ]),
    );
    expect(lectura.error, isNotNull);
    expect(lectura.error, contains('id_producto'));
  });

  test('un archivo vacío no se intenta leer como Excel', () {
    final lectura = PriceListExcelService.leer(Uint8List(0));
    expect(lectura.error, contains('vacío'));
  });

  test('una fila con el mismo USD que la lista no se envía', () {
    final preview = _clasificar([
      _fila('id_producto', 'sku', 'nombre', 'precio_usd'),
      _fila(102, 'REF-COLA', 'Refresco cola', 4), // igual que el USD actual
    ]);
    expect(preview.validas, isEmpty);
    expect(preview.sinCambios, 1);
    expect(preview.puedeConfirmar, isFalse);
  });

  test('exporta las cinco columnas con el CUP de referencia', () {
    final filas = PriceListExcelService.filasExportacion(
      items: const [
        PriceListItem(
          idProducto: 101,
          sku: 'AGUA-500',
          nombre: 'Agua 500 ml',
          usd: 4,
          cup: 1600,
        ),
        PriceListItem(
          idProducto: 102,
          sku: 'REF-COLA',
          nombre: 'Refresco cola',
          usd: 1.1,
        ),
      ],
      tasa: 437.5,
      metodo: 'REDONDEAR_POR_EXCESO',
    );

    expect(filas.first.keys.toList(), [
      'id_producto',
      'sku',
      'nombre',
      'precio_usd',
      'precio_cup_referencia',
    ]);
    expect(filas.first['precio_cup_referencia'], 1600);
    // Sin CUP del servidor se calcula con la tasa y el método de la tienda.
    expect(filas.last['precio_cup_referencia'], 482);
  });

  test('sin tasa el CUP de la exportación queda vacío (D15)', () {
    final filas = PriceListExcelService.filasExportacion(
      items: const [
        PriceListItem(
          idProducto: 101,
          sku: 'AGUA-500',
          nombre: 'Agua 500 ml',
          usd: 4,
        ),
      ],
      tasa: null,
      metodo: 'NO_REDONDEAR',
    );
    expect(filas.single['precio_cup_referencia'], isNull);
  });
}
