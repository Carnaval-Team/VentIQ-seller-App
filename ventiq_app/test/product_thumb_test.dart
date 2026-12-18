import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/widgets/common/product_thumb.dart';

/// Miniatura que no descarga sin permiso.
///
/// Lo importante no es cómo se ve el marcador, sino que **no exista un widget
/// `Image`** mientras el ahorro está activo: si existe, hay petición.
void main() {
  Widget envolver(Widget child) {
    return MaterialApp(
      home: Scaffold(body: Center(child: child)),
    );
  }

  testWidgets('con ahorro activo no se crea ningún Image', (WidgetTester t) async {
    await t.pumpWidget(
      envolver(
        const ProductThumb(
          url: 'https://x.supabase.co/storage/v1/object/public/foto.png',
          atenuar: true,
        ),
      ),
    );

    expect(find.byType(Image), findsNothing);
    // Se ve un marcador tocable.
    expect(find.byIcon(Icons.photo_camera_back_outlined), findsOneWidget);
  });

  testWidgets('tocar el marcador descarga solo esa foto', (WidgetTester t) async {
    await t.pumpWidget(
      envolver(
        const ProductThumb(
          url: 'https://x.supabase.co/storage/v1/object/public/foto.png',
          atenuar: true,
        ),
      ),
    );
    expect(find.byType(Image), findsNothing);

    await t.tap(find.byType(ProductThumb));
    await t.pump();

    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('sin ahorro se descarga directamente', (WidgetTester t) async {
    await t.pumpWidget(
      envolver(
        const ProductThumb(
          url: 'https://x.supabase.co/storage/v1/object/public/foto.png',
        ),
      ),
    );

    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('sin URL no hay Image ni botón, solo el marcador', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(
      envolver(const ProductThumb(url: null, atenuar: false)),
    );

    expect(find.byType(Image), findsNothing);
    expect(find.byIcon(Icons.photo_camera_back_outlined), findsNothing);
  });

  testWidgets('si la transformación falla, reintenta sin bucle infinito', (
    WidgetTester t,
  ) async {
    // Sin red en el test, `Image.network` siempre falla: es el escenario del
    // entorno donde el add-on de Storage no está activo.
    await t.pumpWidget(
      envolver(
        const ProductThumb(
          url:
              'https://x.supabase.co/storage/v1/object/public/images_back/foto.png',
        ),
      ),
    );

    for (int i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }

    // No revienta y sigue habiendo un solo widget vivo: el reintento es una vez.
    expect(t.takeException(), isNull);
    expect(find.byType(ProductThumb), findsOneWidget);
  });

  testWidgets('respeta el tamaño pedido para que quepa en una fila', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(
      envolver(
        const ProductThumb(
          url: 'https://x.supabase.co/foto.png',
          atenuar: true,
          size: 48,
        ),
      ),
    );

    final Size tamano = t.getSize(find.byType(ProductThumb));
    expect(tamano.width, 48);
    expect(tamano.height, 48);
  });
}
