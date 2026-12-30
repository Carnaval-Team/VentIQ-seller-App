import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/utils/gastos_utils.dart';

void main() {
  group('periodos', () {
    final ahora = DateTime(2026, 12, 29, 15, 30);

    test('todo el historial no acota fechas', () {
      final r = rangoGastos(GastosPeriodoPreset.todo, ahora);
      expect(r.desde, isNull);
      expect(r.hasta, isNull);
      expect(r.valido, isTrue);
    });

    test('este mes va del día 1 a hoy', () {
      final r = rangoGastos(GastosPeriodoPreset.mes, ahora);
      expect(r.desde, DateTime(2026, 12, 1));
      expect(r.hasta, DateTime(2026, 12, 29));
      expect(r.valido, isTrue);
    });

    test('esta semana empieza el lunes', () {
      final r = rangoGastos(GastosPeriodoPreset.semana, ahora);
      expect(r.desde, DateTime(2026, 12, 28));
      expect(r.hasta, DateTime(2026, 12, 29));
    });

    test('trimestre y semestre arrancan donde corresponde', () {
      final t = rangoGastos(GastosPeriodoPreset.trimestre, ahora);
      expect(t.desde, DateTime(2026, 10, 1));
      final s = rangoGastos(GastosPeriodoPreset.semestre, ahora);
      expect(s.desde, DateTime(2026, 7, 1));
      final y = rangoGastos(GastosPeriodoPreset.anio, ahora);
      expect(y.desde, DateTime(2026, 1, 1));
    });

    test('personalizado inválido si desde es posterior a hasta', () {
      final r = rangoGastos(
        GastosPeriodoPreset.personalizado,
        ahora,
        desde: DateTime(2026, 12, 30),
        hasta: DateTime(2026, 12, 1),
      );
      expect(r.valido, isFalse);
    });

    test('fechaIso rellena ceros', () {
      expect(fechaIso(DateTime(2026, 1, 5)), '2026-01-05');
    });
  });

  group('importes', () {
    test('acepta enteros, punto y coma decimal', () {
      expect(parsearImporte('25').valor, 25);
      expect(parsearImporte('25.50').valor, 25.5);
      expect(parsearImporte('25,5').valor, 25.5);
      expect(parsearImporte(' 1 000 ').error, isNotNull);
    });

    test('rechaza vacío, cero, negativos y más de dos decimales', () {
      expect(parsearImporte('').error, isNotNull);
      expect(parsearImporte('0').error, isNotNull);
      expect(parsearImporte('-5').error, isNotNull);
      expect(parsearImporte('1.005').error, isNotNull);
      expect(parsearImporte('1.2.3').error, isNotNull);
      expect(parsearImporte('1,2.3').error, isNotNull);
    });

    test('valida descripción y motivo de anulación', () {
      expect(validarDescripcion('   '), isNotNull);
      expect(validarDescripcion('Salario'), isNull);
      expect(validarMotivoAnulacion(' x '), isNotNull);
      expect(validarMotivoAnulacion('Error de captura'), isNull);
    });
  });

  group('dimensiones', () {
    test('cada dimensión tiene etiqueta en español', () {
      expect(etiquetaNaturaleza('personal'), 'Personal');
      expect(etiquetaNaturaleza('depreciacion'), 'Depreciación y amortización');
      expect(etiquetaFuncion('costo_ventas'), 'Costo de ventas');
      expect(etiquetaFuncion('venta'), 'Distribución y venta');
      expect(etiquetaRelacion('no_operativo'), 'No operativo');
      expect(etiquetaComportamiento('variable'), 'Variable');
      expect(etiquetaNaturaleza('otra'), '—');
    });

    test('la subcategoría rellena las cuatro dimensiones', () {
      final dims = dimensionesDeSubcategoria({
        'naturaleza': 'personal',
        'funcion': 'administracion',
        'relacion_operacion': 'operativo',
        'comportamiento': 'fijo',
        'id': 1,
      });
      expect(dims, {
        'naturaleza': 'personal',
        'funcion': 'administracion',
        'relacion_operacion': 'operativo',
        'comportamiento': 'fijo',
      });
    });

    test('el filtro solo envía dimensiones elegidas', () {
      expect(
        construirDimensionesFiltro(
          naturaleza: 'personal',
          comportamiento: 'fijo',
        ),
        {'naturaleza': 'personal', 'comportamiento': 'fijo'},
      );
      expect(construirDimensionesFiltro(), isNull);
    });
  });

  group('respuesta de fn_gasto_listar', () {
    test('lee total CUP, monedas e ítems aunque vengan como num', () {
      final r = {
        'total': 2,
        'total_cup': 1500.5,
        'por_moneda': [
          {'moneda': 'USD', 'monto': 10, 'monto_cup': 400.0, 'cantidad': 1},
          {'moneda': 'CUP', 'monto': 1100.5, 'monto_cup': 1100.5, 'cantidad': 1},
        ],
        'items': [
          {'id': 1, 'descripcion': 'Salario'},
        ],
      };
      expect(totalCupDeRespuesta(r), 1500.5);
      expect(porMonedaDeRespuesta(r), hasLength(2));
      expect(itemsDeRespuesta(r).single['descripcion'], 'Salario');
      expect(totalCupDeRespuesta({'total_cup': '12.5'}), 12.5);
      expect(porMonedaDeRespuesta({'por_moneda': null}), isEmpty);
      expect(itemsDeRespuesta({}), isEmpty);
    });

    test('formato de monto y fecha', () {
      expect(formatoMonto(1234.5, 'USD'), 'USD 1,234.50');
      expect(formatoMonto(0, null), '0.00');
      expect(formatoFechaGasto('2026-12-29'), '29/12/2026');
      expect(formatoFechaGasto(''), '');
    });

    test('etiquetas de salidas de caja', () {
      expect(etiquetaClasificacionSalida('divisa'), 'Compra de divisa');
      expect(etiquetaClasificacionSalida('traslado'), 'Traslado de dinero');
      expect(etiquetaClasificacionSalida(null), '—');
    });
  });
}
