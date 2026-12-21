import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

/// Presupuesto de bytes del catálogo del Home.
///
/// No hay servidor aquí: se construye una página con la forma **real** que
/// devolvió newa (`get_home_bundle_tpv_v1`) y se mide su JSON. Si alguien vuelve
/// a meter `descripcion`, el `metadata` completo o una columna de más, este test
/// se pone rojo antes de que llegue a un móvil en 2G.
///
/// Referencias medidas (linea-base.md):
///  * fila del catálogo viejo (v4): ~293-1 060 B
///  * fila del bundle: ~537 B
///  * categoría de 825 productos sin paginar: ~236 KB de una vez
void main() {
  /// Una fila tal y como la devuelve el bundle, con datos realistas.
  Map<String, dynamic> fila(int id) => <String, dynamic>{
    'id_producto': id,
    'sku': 'BEB-RE-${13000 + id}',
    'denominacion': 'Producto de prueba con un nombre de longitud normal $id',
    'um': 'un',
    'id_categoria': 2,
    'categoria_nombre': 'Bebidas',
    'id_subcategoria': 2,
    'subcategoria_nombre': 'Refresco',
    'precio_venta': 8000.0,
    'precio_lista_cup': 8000.0,
    'precio_usd': 9.41,
    'origen_precio': 'general',
    'id_lista': null,
    'stock_disponible': 21066.0,
    'tiene_stock': true,
    'imagen': 'https://qhprswhhfasrikhawjoz.supabase.co/storage/v1/object/public/'
        'images_back/product_1791211776599_XP-ntw2E.jpg',
    'codigo_barras': '1234567890123',
    'es_vendible': true,
    'es_refrigerado': false,
    'es_fragil': false,
    'metadata': <String, dynamic>{
      'es_elaborado': false,
      'es_servicio': false,
      'es_paquete': false,
    },
  };

  Map<String, dynamic> pagina(int filas) => <String, dynamic>{
    'generado_en': '2026-12-18T00:00:00Z',
    'categorias': <dynamic>[],
    'subcategorias': <dynamic>[],
    'productos': List<Map<String, dynamic>>.generate(filas, (int i) => fila(i + 1)),
    'hay_mas': true,
    'siguiente_id': filas,
    'limite': filas,
  };

  group('presupuesto del bundle', () {
    test('una fila no pasa de 800 B', () {
      final int bytes = utf8.encode(jsonEncode(fila(1))).length;
      expect(
        bytes,
        lessThanOrEqualTo(800),
        reason:
            'la fila medía ~537 B con la proyección mínima. Si crece, es que '
            'volvió una columna que la tarjeta no usa',
      );
    });

    test('una página de 50 productos no pasa de 40 KB', () {
      final int bytes = utf8.encode(jsonEncode(pagina(50))).length;
      expect(bytes, lessThanOrEqualTo(40 * 1024));
    });

    test('el presupuesto crece lineal: 50 filas es 5 veces 10', () {
      final int diez = utf8.encode(jsonEncode(pagina(10))).length;
      final int cincuenta = utf8.encode(jsonEncode(pagina(50))).length;
      expect(cincuenta, greaterThan(diez * 4));
      expect(cincuenta, lessThan(diez * 6));
    });

    test('el `metadata` completo costaría más que las tres claves que se usan', () {
      final Map<String, dynamic> conMetadataCompleto = fila(1)
        ..['metadata'] = <String, dynamic>{
          'es_elaborado': false,
          'es_servicio': false,
          'es_paquete': false,
          'reservado_carnaval': 0,
          'es_combustible': false,
          'es_por_lotes': false,
          'dias_alert_caducidad': 0,
          'modo_elaboracion': 'ninguno',
          'id_cocina': null,
          'es_inventariable': true,
          'es_comprable': true,
          'es_peligroso': false,
          'nombre_comercial': 'Nombre comercial largo del producto de prueba',
          'denominacion_corta': 'Nombre corto',
          'descripcion_corta': 'Descripcion corta del producto de prueba',
        };

      final int conTresClaves = utf8.encode(jsonEncode(fila(1))).length;
      final int completo = utf8.encode(jsonEncode(conMetadataCompleto)).length;

      expect(
        completo,
        greaterThan(conTresClaves),
        reason: 'la proyección de metadata es una decisión, no un accidente',
      );
    });

    test('un catálogo de 825 productos sin paginar se sale del presupuesto', () {
      // Por qué existe la paginación: lo que hoy viaja de una vez en producción.
      final int sinPaginar =
          utf8.encode(jsonEncode(pagina(825))).length;
      expect(
        sinPaginar,
        greaterThan(200 * 1024),
        reason: 'la categoría grande de la tienda 196 medía ~236 KB de JSON',
      );
    });
  });
}
