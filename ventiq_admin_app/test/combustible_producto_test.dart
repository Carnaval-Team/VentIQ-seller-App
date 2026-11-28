// Reglas puras del check «Es combustible» del alta de producto.
//
// Contrato: D10 de `docs/planes/combustibles/PLAN.md` — marcar combustible
// apaga y bloquea Elaborado/Servicio/Paquete, limpia la receta y fuerza
// Inventariable; desmarcar no re-marca nada.
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/utils/reglas_producto_combustible.dart';

void main() {
  group('ReglasCombustible.aplicar — marcar combustible', () {
    test('apaga elaborado, servicio y paquete', () {
      final estado = ReglasCombustible.aplicar(
        esCombustible: true,
        esElaborado: true,
        esServicio: true,
        esPaquete: true,
        esInventariable: true,
      );

      expect(estado.esCombustible, isTrue);
      expect(estado.esElaborado, isFalse);
      expect(estado.esServicio, isFalse);
      expect(estado.esPaquete, isFalse);
    });

    test('fuerza inventariable aunque estuviera apagado', () {
      final estado = ReglasCombustible.aplicar(
        esCombustible: true,
        esElaborado: false,
        esServicio: false,
        esPaquete: false,
        esInventariable: false,
      );

      expect(estado.esInventariable, isTrue);
    });

    test('pide limpiar la receta y el costo de producción', () {
      final estado = ReglasCombustible.aplicar(
        esCombustible: true,
        esElaborado: true,
        esServicio: false,
        esPaquete: false,
        esInventariable: true,
      );

      expect(estado.limpiarIngredientes, isTrue);
    });
  });

  group('ReglasCombustible.aplicar — desmarcar combustible', () {
    test('no re-marca nada: todo lo apagado sigue apagado', () {
      final estado = ReglasCombustible.aplicar(
        esCombustible: false,
        esElaborado: false,
        esServicio: false,
        esPaquete: false,
        esInventariable: true,
      );

      expect(estado.esCombustible, isFalse);
      expect(estado.esElaborado, isFalse);
      expect(estado.esServicio, isFalse);
      expect(estado.esPaquete, isFalse);
      expect(estado.limpiarIngredientes, isFalse);
    });

    test('conserva los checks que el usuario ya tenía marcados', () {
      final estado = ReglasCombustible.aplicar(
        esCombustible: false,
        esElaborado: true,
        esServicio: false,
        esPaquete: true,
        esInventariable: false,
      );

      expect(estado.esElaborado, isTrue);
      expect(estado.esPaquete, isTrue);
      expect(estado.esInventariable, isFalse);
      expect(estado.limpiarIngredientes, isFalse);
    });
  });

  group('ReglasCombustible.aplicarTipo con combustible activo', () {
    final combustible = ReglasCombustible.aplicar(
      esCombustible: true,
      esElaborado: false,
      esServicio: false,
      esPaquete: false,
      esInventariable: true,
    );

    test('marcar servicio se ignora: el check está bloqueado', () {
      final estado = ReglasCombustible.aplicarTipo(
        actual: combustible,
        tipo: TipoProductoExcluido.servicio,
        valor: true,
      );

      expect(estado, combustible);
      expect(estado.esServicio, isFalse);
    });

    test('tampoco se puede marcar elaborado ni paquete', () {
      for (final tipo in TipoProductoExcluido.values) {
        final estado = ReglasCombustible.aplicarTipo(
          actual: combustible,
          tipo: tipo,
          valor: true,
        );
        expect(estado, combustible, reason: 'tipo $tipo debe ignorarse');
      }
    });

    test('los tres checks quedan reportados como bloqueados', () {
      expect(ReglasCombustible.tipoBloqueado(true), isTrue);
      expect(ReglasCombustible.tipoBloqueado(false), isFalse);
    });
  });

  group('ReglasCombustible.aplicarTipo sin combustible', () {
    const normal = EstadoFlagsProducto(
      esCombustible: false,
      esElaborado: true,
      esServicio: true,
      esPaquete: false,
      esInventariable: true,
    );

    test('apagar elaborado o servicio limpia la receta', () {
      final sinElaborado = ReglasCombustible.aplicarTipo(
        actual: normal,
        tipo: TipoProductoExcluido.elaborado,
        valor: false,
      );
      final sinServicio = ReglasCombustible.aplicarTipo(
        actual: normal,
        tipo: TipoProductoExcluido.servicio,
        valor: false,
      );

      expect(sinElaborado.esElaborado, isFalse);
      expect(sinElaborado.limpiarIngredientes, isTrue);
      expect(sinServicio.esServicio, isFalse);
      expect(sinServicio.limpiarIngredientes, isTrue);
    });

    test('marcar paquete no toca la receta ni los otros tipos', () {
      final estado = ReglasCombustible.aplicarTipo(
        actual: normal,
        tipo: TipoProductoExcluido.paquete,
        valor: true,
      );

      expect(estado.esPaquete, isTrue);
      expect(estado.esElaborado, isTrue);
      expect(estado.esServicio, isTrue);
      expect(estado.limpiarIngredientes, isFalse);
    });
  });

  test('el subtítulo de los checks bloqueados es el del plan', () {
    expect(ReglasCombustible.subtituloBloqueado, 'No aplica a combustibles');
  });
}