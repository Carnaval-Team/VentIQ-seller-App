import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/utils/imagen_thumb.dart';

/// Construcción de la URL de miniatura.
///
/// El objetivo es que una foto de producto de cientos de KB se sirva como
/// miniatura de decenas: es el 95 % del peso de una lista con fotos.
void main() {
  const String objeto =
      'https://qhprswhhfasrikhawjoz.supabase.co/storage/v1/object/public/'
      'images_back/product_1790439131800_Captura%20de%20pantalla%20.png';
  const String render =
      'https://qhprswhhfasrikhawjoz.supabase.co/storage/v1/render/image/public/'
      'images_back/product_1790439131800_Captura%20de%20pantalla%20.png';

  test('convierte object storage en render con tamaño y calidad', () {
    final String? salida = urlMiniatura(objeto, px: 96);

    expect(salida, startsWith(render));
    expect(salida, contains('width=96'));
    expect(salida, contains('height=96'));
    expect(salida, contains('resize=cover'));
    expect(salida, contains('quality=60'));
  });

  test('conserva el nombre escapado (%20) sin re-codificarlo', () {
    final String? salida = urlMiniatura(objeto, px: 96);
    expect(salida, contains('Captura%20de%20pantalla%20.png'));
  });

  test('una URL que ya es render no duplica parámetros', () {
    final String? salida = urlMiniatura('$render?width=400&quality=90', px: 96);

    expect(salida, contains('width=96'));
    expect(salida, isNot(contains('width=400')));
    expect('width=96&height=96'.allMatches(salida!).length, 1);
    expect(salida.split('/render/image/').length, 2);
  });

  test('un CDN externo se deja intacto', () {
    const String externa =
        'https://img2.elyerromenu.com/images/coca-family-shop/base.webp';
    expect(urlMiniatura(externa), externa);
  });

  test('null y vacío siguen siendo null', () {
    expect(urlMiniatura(null), isNull);
    expect(urlMiniatura('   '), isNull);
  });

  test('el ancho se acota para no pedir barbaridades', () {
    expect(urlMiniatura(objeto, px: 5000), contains('width=800'));
    expect(urlMiniatura(objeto, px: 0), contains('width=96'));
  });

  test('los objetos que no son de imágenes no se tocan', () {
    const String apk =
        'https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/object/public/'
        'apk/inventtia%20catalogo.apk';
    // Sin add-on no hay camino de render: se devuelve la original.
    expect(urlMiniatura(apk), apk);
  });

  group('tieneTransformacion', () {
    test('true cuando hay algo que transformar', () {
      expect(tieneTransformacion(objeto), isTrue);
    });

    test('false con CDN externo, null o vacío', () {
      expect(
        tieneTransformacion('https://img2.elyerromenu.com/x.webp'),
        isFalse,
      );
      expect(tieneTransformacion(null), isFalse);
      expect(tieneTransformacion(''), isFalse);
    });
  });
}
