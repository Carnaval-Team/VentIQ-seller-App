import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ventiq_admin_app/models/wapi_envio_log.dart';
import 'package:ventiq_admin_app/models/wapi_envio_tanda.dart';
import 'package:ventiq_admin_app/widgets/wapi_centro_control.dart';
import 'package:ventiq_admin_app/widgets/wapi_ui.dart';

/// Smoke test del bloque "centro de control" portado de Stitch.
///
/// POR QUÉ A 390 px
///   El admin se usa en teléfono. Los overflows de `Row` no los ve `dart
///   analyze`: sólo aparecen al medir con un ancho real, y en producción se ven
///   como rayas amarillas y negro. Aquí se fija el viewport, se pinta el bloque
///   con datos fijos y se exige que no haya excepción.
void main() {
  Future<void> pintar(
    WidgetTester tester,
    Widget child, {
    Size tamano = const Size(390, 844),
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = tamano;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: tamano,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Widget hero({DateTime? senal, bool vinculado = true}) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WapiHeroBot(
            nombre: 'Ventas · Sucursal Centro',
            telefono: '+53 5 555 1234',
            estadoLabel: 'Conectado',
            estadoColor: WapiTokens.exito,
            ultimaSenal: senal ?? DateTime.now().subtract(const Duration(minutes: 2)),
            vinculado: vinculado,
            onSalud: () {},
          ),
        ],
      );

  group('WapiHeroBot', () {
    testWidgets('se pinta a 390 px sin overflow', (tester) async {
      await pintar(tester, hero());
      expect(tester.takeException(), isNull);
      expect(find.text('Conectado'), findsOneWidget);
      expect(find.textContaining('+53 5 555 1234'), findsOneWidget);
      expect(find.textContaining('Última señal hace 2 min'), findsOneWidget);
    });

    testWidgets('aguanta 320 px con textScale 1.4 (nombre largo)', (tester) async {
      await pintar(
        tester,
        hero(senal: DateTime.now().subtract(const Duration(days: 2))),
        tamano: const Size(320, 640),
        textScale: 1.4,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('sin vincular muestra el chip de QR', (tester) async {
      await pintar(tester, hero(vinculado: false));
      expect(find.text('Sin vincular'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('nombre vacío no revienta la inicial', (tester) async {
      await pintar(
        tester,
        WapiHeroBot(
          nombre: '  ',
          estadoLabel: 'Sin señal',
          estadoColor: WapiTokens.textoSecundario,
        ),
      );
      expect(find.text('?'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('WapiKpiGrid', () {
    const resumen = WapiResumenHoy(
      mensajes: 128,
      entregados: 96,
      pendientes: 12,
      fallidos: 3,
    );

    testWidgets('2 columnas a 390 px', (tester) async {
      await pintar(tester, const WapiKpiGrid(resumen: resumen));
      expect(tester.takeException(), isNull);
      expect(find.text('MENSAJES HOY'), findsOneWidget);
      expect(find.text('128'), findsOneWidget);
      expect(find.text('FALLIDOS'), findsOneWidget);
    });

    testWidgets('4 columnas a 1280 px', (tester) async {
      await pintar(
        tester,
        const WapiKpiGrid(resumen: resumen, columnas: 4),
        tamano: const Size(1280, 900),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('cifras grandes no desbordan la celda', (tester) async {
      await pintar(
        tester,
        const WapiKpiGrid(
          resumen: WapiResumenHoy(
            mensajes: 99999,
            entregados: 99999,
            pendientes: 99999,
            fallidos: 99999,
          ),
        ),
        tamano: const Size(320, 640),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('día sin actividad muestra guion, no 0 %', (tester) async {
      await pintar(tester, const WapiKpiGrid(resumen: WapiResumenHoy.vacio));
      expect(find.text('—'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('WapiEstadoVacio y WapiTiraFallo', () {
    testWidgets('estado vacío con pasos numerados', (tester) async {
      await pintar(
        tester,
        WapiEstadoVacio(
          icono: Icons.qr_code_2,
          titulo: 'Aún no has vinculado tu WhatsApp',
          cuerpo: 'Escanea un código QR desde tu teléfono.',
          pasos: const [
            'Abre WhatsApp en tu teléfono',
            'Toca Dispositivos vinculados',
            'Escanea el código',
          ],
          accion: FilledButton(
            onPressed: () {},
            child: const Text('Vincular ahora'),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('2.'), findsOneWidget);
      expect(find.text('Vincular ahora'), findsOneWidget);
    });

    testWidgets('tira de fallo llama a reintentar', (tester) async {
      var pulsado = 0;
      await pintar(
        tester,
        WapiTiraFallo(
          titulo: 'No pudimos conectar',
          cuerpo: 'Revisa tu conexión. Lo cargado se queda en pantalla.',
          detalle: 'SocketException: Connection refused',
          onReintentar: () => pulsado++,
        ),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Reintentar'));
      await tester.pump();
      expect(pulsado, 1);
    });
  });

  group('WapiResumenHoy', () {
    WapiEnvioLog log(int id, WapiEnvioEstado estado, DateTime creado) =>
        WapiEnvioLog(
          id: id,
          idTienda: 65,
          chatId: '1203@g.us',
          tipoEnvio: 'manual',
          estado: estado,
          createdAt: creado,
        );

    test('cuenta sólo las tandas de hoy y calcula el porcentaje', () {
      final ahora = DateTime(2026, 12, 8, 15);
      final hoy = WapiEnvioTanda.agrupar([
        log(1, WapiEnvioEstado.enviado, ahora.subtract(const Duration(hours: 2))),
        log(2, WapiEnvioEstado.enviado, ahora.subtract(const Duration(hours: 2))),
        log(3, WapiEnvioEstado.enviado, ahora.subtract(const Duration(hours: 2))),
        log(4, WapiEnvioEstado.pendiente, ahora.subtract(const Duration(hours: 2))),
        log(5, WapiEnvioEstado.fallido, ahora.subtract(const Duration(hours: 2))),
      ]);
      // Tanda de ayer: no debe sumar.
      final ayer = WapiEnvioTanda.agrupar([
        log(9, WapiEnvioEstado.enviado, ahora.subtract(const Duration(days: 1))),
      ]);

      final r = WapiResumenHoy.desdeTandas([...hoy, ...ayer], ahora: ahora);
      expect(r.mensajes, 5);
      expect(r.entregados, 3);
      expect(r.pendientes, 1);
      expect(r.fallidos, 1);
      expect(r.porcentajeEntregado, 60);
      expect(r.entregadosTexto, '60 %');
    });

    test('sin mensajes el porcentaje es null, no 0', () {
      final r = WapiResumenHoy.desdeTandas([], ahora: DateTime(2026, 12, 8));
      expect(r.mensajes, 0);
      expect(r.porcentajeEntregado, isNull);
      expect(r.entregadosTexto, '—');
    });

    test('hace() escala de segundos a días', () {
      final ref = DateTime(2026, 12, 8, 12);
      expect(WapiResumenHoy.hace(ref.subtract(const Duration(seconds: 20)), ahora: ref),
          'hace un momento');
      expect(WapiResumenHoy.hace(ref.subtract(const Duration(minutes: 5)), ahora: ref),
          'hace 5 min');
      expect(WapiResumenHoy.hace(ref.subtract(const Duration(hours: 3)), ahora: ref),
          'hace 3 h');
      expect(WapiResumenHoy.hace(ref.subtract(const Duration(days: 2)), ahora: ref),
          'hace 2 d');
    });
  });
}
