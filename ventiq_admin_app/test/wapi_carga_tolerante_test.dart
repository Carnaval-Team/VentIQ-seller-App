import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ventiq_admin_app/services/wapi_tutorial_store.dart';
import 'package:ventiq_admin_app/utils/wapi_carga.dart';
import 'package:ventiq_admin_app/widgets/tutorial_guiado.dart';
import 'package:ventiq_admin_app/widgets/wapi_tutorial_pasos.dart';

/// Contratos de la capa que evita que la sección "Notificación a Clientes" se
/// caiga entera y del tutorial guiado.
///
/// Lo que se protege aquí:
///   1. Un fallo de una sección NUNCA se propaga como excepción.
///   2. Un `null` de negocio ("no hay programación") no se confunde con fallo.
///   3. Lo que falla conserva el valor anterior en pantalla.
///   4. Un timeout de red no se traduce a "no tienes licencia".
///   5. El tutorial se recuerda por usuario+tienda y cada paso está anclado.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WapiCarga', () {
    test('ok con valor nulo sigue siendo ok (no hay programación ≠ fallo)', () {
      const c = WapiCarga<String?>.ok(null);
      expect(c.ok, isTrue);
      expect(c.fallo, isFalse);
      expect(c.valor, isNull);
    });

    test('fallo no expone valor y sí error', () {
      const f = WapiFalloCarga(
        seccion: WapiSeccion.bots,
        tipo: WapiFallaTipo.conexion,
        titulo: 'No pudimos conectar',
        explicacion: 'x',
        detalle: 'SocketException',
      );
      const c = WapiCarga<List<String>>.fallo(f);
      expect(c.ok, isFalse);
      expect(c.valor, isNull);
      expect(c.error.seccion, WapiSeccion.bots);
    });

    test('un fallo conserva el dato anterior en lugar de borrarlo', () {
      const anterior = ['bot-a'];
      const f = WapiFalloCarga(
        seccion: WapiSeccion.bots,
        tipo: WapiFallaTipo.servidor,
        titulo: 'x',
        explicacion: 'y',
        detalle: 'z',
      );
      const c = WapiCarga<List<String>>.fallo(f);
      expect(c.valorOSiFalla(anterior), anterior);
    });

    test('cargarSeccion no propaga la excepción', () async {
      final c = await cargarSeccion<int>(
        WapiSeccion.historial,
        () async => throw StateError('boom'),
      );
      expect(c.ok, isFalse);
      expect(c.error.seccion, WapiSeccion.historial);
      expect(c.error.detalle, contains('boom'));
    });

    test('cargarSeccion devuelve el valor cuando todo va bien', () async {
      final c = await cargarSeccion<String>(
        WapiSeccion.destinos,
        () async => 'ok',
      );
      expect(c.ok, isTrue);
      expect(c.valor, 'ok');
    });
  });

  group('traducirFallo', () {
    test('un timeout de red se clasifica como conexión y es reintentable', () {
      final f = traducirFallo(
        WapiSeccion.licencia,
        TimeoutException('después de 15 s'),
      );
      expect(f.tipo, WapiFallaTipo.conexion);
      expect(f.reintentable, isTrue);
      // El bug que se corrige: un timeout NO puede acabar en "no tienes
      // licencia" y pintar la pantalla de venta.
      expect(f.titulo.toLowerCase(), isNot(contains('licencia')));
    });

    test('tabla inexistente se clasifica como esquema y no se reintenta solo', () {
      final f = traducirFallo(
        WapiSeccion.agotado,
        Exception('relation "app_wapi_agotado_config" does not exist (42P01)'),
      );
      expect(f.tipo, WapiFallaTipo.esquema);
      expect(f.reintentable, isFalse);
      expect(f.queHacer, contains('soporte'));
    });

    test('sesión caducada no invita a reintentar', () {
      final f = traducirFallo(
        WapiSeccion.bots,
        Exception('JWT expired'),
      );
      expect(f.tipo, WapiFallaTipo.sesion);
      expect(f.reintentable, isFalse);
    });

    test('error del servidor es reintentable', () {
      final f = traducirFallo(
        WapiSeccion.programacion,
        Exception('PostgrestException(message: boom, code: 500)'),
      );
      expect(f.tipo, WapiFallaTipo.servidor);
      expect(f.reintentable, isTrue);
    });

    test('cada sección nombra lo que falló en lenguaje de negocio', () {
      expect(WapiSeccion.bots.etiqueta, 'tus bots');
      expect(WapiSeccion.historial.etiqueta, 'el historial de envíos');
      // Nunca el nombre técnico.
      expect(WapiSeccion.agotado.etiqueta, isNot(contains('agotado_config')));
    });
  });

  group('WapiFallosCarga', () {
    test('cuenta fallos y elige el más relevante para el titular', () {
      final f = WapiFallosCarga()..empezar(4);
      f.agregar(const WapiFalloCarga(
        seccion: WapiSeccion.historial,
        tipo: WapiFallaTipo.esquema,
        titulo: 'a',
        explicacion: 'a',
        detalle: 'a',
      ));
      f.agregar(const WapiFalloCarga(
        seccion: WapiSeccion.bots,
        tipo: WapiFallaTipo.conexion,
        titulo: 'b',
        explicacion: 'b',
        detalle: 'b',
      ));
      expect(f.cantidad, 2);
      // Conexión pesa más: es lo que el usuario puede arreglar.
      expect(f.principal!.tipo, WapiFallaTipo.conexion);
      expect(f.todoFallo, isFalse);
    });

    test('todoFallo sólo si fallaron todas las secciones', () {
      final f = WapiFallosCarga()
        ..empezar(1)
        ..agregar(const WapiFalloCarga(
          seccion: WapiSeccion.bots,
          tipo: WapiFallaTipo.conexion,
          titulo: 'a',
          explicacion: 'a',
          detalle: 'a',
        ));
      expect(f.todoFallo, isTrue);
    });

    test('empezar limpia los fallos de la carga anterior', () {
      final f = WapiFallosCarga()..empezar(2);
      f.agregar(const WapiFalloCarga(
        seccion: WapiSeccion.bots,
        tipo: WapiFallaTipo.conexion,
        titulo: 'a',
        explicacion: 'a',
        detalle: 'a',
      ));
      f.empezar(2);
      expect(f.hayFallos, isFalse);
    });
  });

  group('WapiTutorialStore', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('la clave separa usuario y tienda', () async {
      final prefs = await SharedPreferences.getInstance();
      final a = await WapiTutorialStore.paraTienda(7, usuario: 'u1', prefs: prefs);
      final b = await WapiTutorialStore.paraTienda(8, usuario: 'u1', prefs: prefs);
      final c = await WapiTutorialStore.paraTienda(7, usuario: 'u2', prefs: prefs);
      expect(a.clave, isNot(b.clave));
      expect(a.clave, isNot(c.clave));
    });

    test('no visto por defecto, visto tras marcar, y se puede reiniciar', () async {
      final prefs = await SharedPreferences.getInstance();
      final s = await WapiTutorialStore.paraTienda(7, usuario: 'u1', prefs: prefs);
      expect(s.yaVisto, isFalse);
      await s.marcarVisto();
      expect(s.yaVisto, isTrue);
      await s.reiniciar();
      expect(s.yaVisto, isFalse);
    });

    test('marcar visto en una tienda no silencia el tutorial de otra', () async {
      final prefs = await SharedPreferences.getInstance();
      await (await WapiTutorialStore.paraTienda(7, usuario: 'u1', prefs: prefs))
          .marcarVisto();
      final otra = await WapiTutorialStore.paraTienda(8, usuario: 'u1', prefs: prefs);
      expect(otra.yaVisto, isFalse);
    });
  });

  group('Tutorial: pasos', () {
    List<PasoGuiado> build({
      bool haySesiones = true,
      bool hayProgramacion = true,
      bool hayAgotado = true,
    }) =>
        pasosTutorialWapi(
          kBots: GlobalKey(),
          kEnvio: GlobalKey(),
          kProgramacion: GlobalKey(),
          kAgotado: GlobalKey(),
          kHistorial: GlobalKey(),
          haySesiones: haySesiones,
          hayProgramacion: hayProgramacion,
          hayAgotadoDisponible: hayAgotado,
        );

    test('sin bot, el primer paso explica cómo crear uno', () {
      final p = build(haySesiones: false);
      expect(p.first.titulo, isNot(contains('Este es tu bot')));
      expect(p.first.texto, contains('escanea el código QR'));
    });

    test('sin avisos de agotado disponibles se omite ese paso', () {
      final con = build(hayAgotado: true).length;
      final sin = build(hayAgotado: false).length;
      expect(con - sin, 1);
    });

    test('todos los pasos tienen título y texto', () {
      for (final p in build()) {
        expect(p.titulo.trim(), isNotEmpty);
        expect(p.texto.trim(), isNotEmpty);
      }
    });

    test('cada GlobalKey de los pasos está anclada en la pantalla', () {
      final fuente = File(
        'lib/screens/wapi_notifications_screen.dart',
      ).readAsStringSync();
      // El motor salta en silencio un paso cuya clave no esté montada; este
      // guardarraíl evita que un refactor deje pasos huérfanos que nadie ve.
      for (final clave in [
        '_kBots',
        '_kEnvio',
        '_kProgramacion',
        '_kAgotado',
        '_kHistorial',
      ]) {
        expect(
          fuente.contains('key: $clave'),
          isTrue,
          reason: '$clave se usa en un paso del tutorial pero no está anclada '
              'a ningún widget: ese paso se saltaría sin explicar nada.',
        );
      }
    });
  });
}
