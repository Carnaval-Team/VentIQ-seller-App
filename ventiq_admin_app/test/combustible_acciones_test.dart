// Contrato de las acciones del isotanque (fase 6).
//
// Todo lo que se prueba aquí es puro: cómo se traduce el error del RPC a un
// mensaje de cliente final, cuándo una cantidad es válida contra la existencia,
// cuándo ofrecer «existencia inicial» y cómo se presenta un replay idempotente.
// Sin red: los textos del servidor se reproducen literales tal como los lanza
// `lib/sql/combustible/04_acciones.sql`.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/utils/combustible_acciones.dart';

void main() {
  group('cantidad tecleada', () {
    test('acepta punto y coma decimal', () {
      expect(cantidadDeTextoCombustible('12.5'), 12.5);
      expect(cantidadDeTextoCombustible('12,5'), 12.5);
      expect(cantidadDeTextoCombustible(' 8 '), 8);
    });

    test('no convierte una cifra con separador de miles en milésimas', () {
      expect(cantidadDeTextoCombustible('1,800'), 1800);
      expect(cantidadDeTextoCombustible('1,800.5'), 1800.5);
      expect(cantidadDeTextoCombustible('1.800,5'), 1800.5);
    });

    test('texto no numérico devuelve null', () {
      expect(cantidadDeTextoCombustible(''), isNull);
      expect(cantidadDeTextoCombustible('abc'), isNull);
      expect(cantidadDeTextoCombustible('5 L'), isNull);
    });
  });

  group('validación de cantidad', () {
    test('entrada: solo exige un número mayor que cero', () {
      expect(validarCantidadCombustible(''), 'Escribe la cantidad.');
      expect(validarCantidadCombustible('abc'),
          'Escribe una cantidad válida (solo números).');
      expect(validarCantidadCombustible('0'), 'La cantidad debe ser mayor que cero.');
      expect(validarCantidadCombustible('-3'), 'La cantidad debe ser mayor que cero.');
      expect(validarCantidadCombustible('20'), isNull);
    });

    test('con tope: el mensaje dice cuánto queda', () {
      expect(
        validarCantidadCombustible('30', disponible: 20),
        'Solo hay 20 L disponibles.',
      );
      expect(validarCantidadCombustible('20', disponible: 20), isNull);
    });

    test('merma: bloquea contra la existencia teórica del isotanque', () {
      expect(
        validarMermaCombustible(
          '30',
          existenciaTeorica: 20,
          stockReal: 500,
        ),
        'No puedes retirar más de lo que hay en el isotanque: quedan 20 L.',
      );
      expect(
        validarMermaCombustible('20', existenciaTeorica: 20, stockReal: 500),
        isNull,
      );
    });

    test('merma: bloquea contra el stock real cuando hay descuadre', () {
      final texto = validarMermaCombustible(
        '30',
        existenciaTeorica: 500,
        stockReal: 10,
      );
      expect(texto, isNotNull);
      expect(texto, contains('No puedes retirar más de lo que hay en los almacenes'));
      expect(texto, contains('10 L'));
      expect(texto, contains('descuadre'));
    });

    test('merma: una existencia negativa se lee como cero', () {
      final texto = validarMermaCombustible(
        '1',
        existenciaTeorica: -5,
        stockReal: 100,
      );
      expect(texto, contains('quedan 0 L'));
    });
  });

  group('existencia inicial', () {
    test('se ofrece con stock real y sin ninguna inicial', () {
      expect(
        mostrarExistenciaInicialCombustible(
          stockReal: 100,
          inicialesPorIsotanque: const [],
        ),
        isTrue,
      );
      expect(
        mostrarExistenciaInicialCombustible(
          stockReal: 100,
          inicialesPorIsotanque: const [0, 0],
        ),
        isTrue,
      );
    });

    test('no se ofrece sin stock o con una inicial ya asignada', () {
      expect(
        mostrarExistenciaInicialCombustible(
          stockReal: 0,
          inicialesPorIsotanque: const [],
        ),
        isFalse,
      );
      expect(
        mostrarExistenciaInicialCombustible(
          stockReal: 100,
          inicialesPorIsotanque: const [50],
        ),
        isFalse,
      );
    });
  });

  group('errores del RPC traducidos', () {
    test('MERMA_EXCEDE_EXISTENCIA: dice cuánto queda, no el código', () {
      final mensaje = mensajeErrorCombustible(
        'MERMA_EXCEDE_EXISTENCIA: la merma de 5 excede la existencia teórica '
        'disponible de 3 en el isotanque T-01',
      );
      expect(
        mensaje,
        'No puedes retirar más de lo que hay en el isotanque: quedan 3 L.',
      );
      expect(mensaje, isNot(contains('MERMA_EXCEDE_EXISTENCIA')));
      expect(mensaje, isNot(contains('T-01')));
    });

    test('MERMA_EXCEDE_EXISTENCIA: respeta la unidad del producto', () {
      expect(
        mensajeErrorCombustible(
          'MERMA_EXCEDE_EXISTENCIA: la merma de 5 excede la existencia teórica '
          'disponible de 3 en el isotanque T-01',
          unidad: 'gal',
        ),
        'No puedes retirar más de lo que hay en el isotanque: quedan 3 gal.',
      );
    });

    test('MERMA_EXCEDE_STOCK: manda a revisar el descuadre', () {
      final mensaje = mensajeErrorCombustible(
        'MERMA_EXCEDE_STOCK: la merma de 50 excede el stock real disponible de '
        '40 en los almacenes de la tienda (hay descuadre con el sub-libro)',
      );
      expect(mensaje, contains('stock real permite 40 L'));
      expect(mensaje, contains('descuadre'));
      expect(mensaje, isNot(contains('MERMA_EXCEDE_STOCK')));
    });

    test('inicial ya asignada: explica cómo corregir', () {
      final mensaje = mensajeErrorCombustible(
        'INICIAL_YA_ASIGNADA: el isotanque T-01 del producto 9 ya tiene '
        'existencia inicial de 100',
      );
      expect(mensaje, contains('ya tiene una existencia inicial asignada'));
      expect(mensaje, contains('Mermar'));
    });

    test('clave de idempotencia reusada: pide cerrar y empezar de nuevo', () {
      expect(
        mensajeErrorCombustible(
          'IDEMPOTENCY_KEY_REUSED: la clave abc ya se usó con otra recepción '
          'de combustible',
        ),
        contains('Cierra esta ventana'),
      );
    });

    test('errores del motor sin código se reconocen por texto', () {
      expect(
        mensajeErrorCombustible(
          'Solo el dueño, un gerente o un superadmin puede mermar combustible '
          'en la tienda 4',
        ),
        contains('Solo el dueño, un gerente o un superadministrador'),
      );
      expect(
        mensajeErrorCombustible('Se requiere un usuario autenticado'),
        contains('sesión no está activa'),
      );
    });

    test('quita el envoltorio de PostgrestException', () {
      final mensaje = mensajeErrorCombustible(
        'PostgrestException(message: CANTIDAD_INVALIDA: la cantidad a mermar '
        'debe ser mayor que cero, code: 22023, details: null, hint: null)',
      );
      expect(mensaje, 'La cantidad debe ser mayor que cero.');
    });

    test('código desconocido: mensaje genérico y cero jerga', () {
      final mensaje = mensajeErrorCombustible('FOO_BAR: algo interno del motor');
      expect(mensaje, contains('No se pudo completar la operación'));
      expect(mensaje, isNot(contains('FOO_BAR')));
    });

    test('vacío o basura: mensaje genérico', () {
      expect(mensajeErrorCombustible(''), contains('No se pudo completar'));
      expect(
        mensajeErrorCombustible('null'),
        contains('No se pudo completar'),
      );
    });

    test('codigoErrorCombustible separa el código del texto', () {
      expect(
        codigoErrorCombustible('MERMA_EXCEDE_STOCK: no hay stock'),
        'MERMA_EXCEDE_STOCK',
      );
      expect(
        codigoErrorCombustible('Solo el dueño, un gerente...'),
        isNull,
      );
    });
  });

  group('resultado de la acción', () {
    test('recepción nueva: cifra real del servidor', () {
      final mensaje = mensajeResultadoCombustible({
        'status': 'ok',
        'idempotent_replay': false,
        'tipo': 'recepcion',
        'isotanque': 'T-01',
        'cantidad': 20,
      });
      expect(mensaje, contains('Recepción registrada en T-01: +20 L'));
      expect(mensaje, isNot(contains('ya se había registrado')));
    });

    test('merma nueva: signo negativo', () {
      final mensaje = mensajeResultadoCombustible({
        'status': 'ok',
        'idempotent_replay': false,
        'tipo': 'merma',
        'isotanque': 'T-01',
        'cantidad': 5.5,
      });
      expect(mensaje, contains('Merma registrada en T-01: −5.5 L'));
    });

    test('inicial: dice que no movió stock', () {
      final mensaje = mensajeResultadoCombustible({
        'status': 'ok',
        'tipo': 'inicial',
        'isotanque': 'T-01',
        'cantidad': 365888,
        'stock_movido': false,
      });
      expect(mensaje, contains('Existencia inicial de 365,888 L'));
      expect(mensaje, contains('No movió stock'));
    });

    test('replay: se cuenta como «ya se había registrado»', () {
      final respuesta = {
        'status': 'ok',
        'idempotent_replay': true,
        'tipo': 'recepcion',
        'isotanque': 'T-01',
        'cantidad': 20,
      };
      expect(esReplayIdempotenteCombustible(respuesta), isTrue);
      final mensaje = mensajeResultadoCombustible(respuesta);
      expect(mensaje, contains('ya se había registrado'));
      expect(mensaje, contains('no se duplicó nada'));
      expect(mensaje, isNot(contains('Recepción registrada')));
    });

    test('replay de merma lo dice como merma', () {
      final mensaje = mensajeResultadoCombustible({
        'idempotent_replay': true,
        'tipo': 'merma',
        'isotanque': 'T-02',
        'cantidad': 3,
      });
      expect(mensaje, contains('Esa merma ya se había registrado'));
    });

    test('idempotent_replay ausente no es replay', () {
      expect(esReplayIdempotenteCombustible({'status': 'ok'}), isFalse);
      expect(esReplayIdempotenteCombustible(null), isFalse);
      expect(
        esReplayIdempotenteCombustible({'idempotent_replay': 'true'}),
        isFalse,
      );
    });
  });

  group('botón de merma en el detalle de stock', () {
    test('se habilita con permiso y existencia', () {
      expect(
        motivoBotonMermaIsotanque(
          permisosListos: true,
          puedeMermar: true,
          existenciaTeorica: 10,
        ),
        isNull,
      );
    });

    test('explica el rol y el tanque vacío', () {
      expect(
        motivoBotonMermaIsotanque(
          permisosListos: false,
          puedeMermar: false,
          existenciaTeorica: 10,
        ),
        'Comprobando permisos…',
      );
      expect(
        motivoBotonMermaIsotanque(
          permisosListos: true,
          puedeMermar: false,
          existenciaTeorica: 10,
        ),
        contains('gerente o dueño'),
      );
      expect(
        motivoBotonMermaIsotanque(
          permisosListos: true,
          puedeMermar: true,
          existenciaTeorica: 0,
        ),
        contains('no tiene existencia'),
      );
      expect(
        motivoBotonMermaIsotanque(
          permisosListos: true,
          puedeMermar: true,
          existenciaTeorica: 0,
          delProducto: true,
        ),
        contains('los isotanques'),
      );
    });

    test('el aviso nombra los tanques que recibieron la merma', () {
      expect(
        textoAtribucionMerma([
          {'isotanque': 'ISO-A', 'cantidad': 20},
          {'isotanque': 'ISO-B', 'cantidad': 5},
        ]),
        'Merma atribuida a ISO-A y ISO-B.',
      );
    });
  });

  group('permisos', () {
    test('las claves nuevas existen para gerente', () {
      final fuente =
          File('lib/services/permissions_service.dart').readAsStringSync();
      final matriz = fuente.substring(fuente.indexOf('_actionPermissions'));

      for (final clave in [
        'inventory.receive_fuel',
        'inventory.shrink_fuel',
      ]) {
        final inicio = matriz.indexOf("'$clave'");
        expect(inicio, greaterThan(-1), reason: 'falta la clave $clave');

        final fin = matriz.indexOf('],', inicio);
        expect(fin, greaterThan(inicio), reason: '$clave quedó mal formada');

        final roles = matriz.substring(inicio, fin);
        expect(roles, contains('UserRole.gerente'));
        expect(roles, isNot(contains('UserRole.auditor')));
        expect(roles, isNot(contains('UserRole.almacenero')));
        expect(roles, isNot(contains('UserRole.vendedor')));
      }
    });

    test('el mapa sigue cerrado por defecto: las claves no son globales', () {
      final fuente =
          File('lib/services/permissions_service.dart').readAsStringSync();
      // El dueño pasa siempre antes de mirar la matriz; el resto depende de ella.
      expect(fuente, contains('if (role == UserRole.dueno)'));
      expect(fuente, contains('// Si no está en la matriz, denegar por defecto'));
    });
  });
}