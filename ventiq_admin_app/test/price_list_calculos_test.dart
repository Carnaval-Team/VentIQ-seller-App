// Cálculos puros de las listas de precios (F3 del admin).
//
// Cubre lo que el contrato deja replicar en el cliente: el CUP de referencia
// (D20, casos S5 del plan), la vista previa del ajuste porcentual (S14/S15) y
// la agrupación del historial por `id_lote` (D18).
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/price_list.dart';
import 'package:ventiq_admin_app/utils/price_list_calculos.dart';

PriceListItem _item(int id, double usd) => PriceListItem(
  idProducto: id,
  sku: 'SKU$id',
  nombre: 'Producto $id',
  usd: usd,
);

void main() {
  group('CUP de referencia (fn_lista_precio_redondear)', () {
    test('cada método con tasa 437,5 y 1,1 USD (S5 del plan)', () {
      // NO_REDONDEAR y REDONDEAR_POR_DEFECTO: entero más cercano.
      expect(
        cupListaReferencia(usd: 1.1, tasa: 437.5, metodo: 'NO_REDONDEAR'),
        481,
      );
      expect(
        cupListaReferencia(usd: 1.1, tasa: 437.5, metodo: 'REDONDEAR_POR_DEFECTO'),
        481,
      );
      expect(
        cupListaReferencia(usd: 1.1, tasa: 437.5, metodo: 'REDONDEAR_POR_EXCESO'),
        482,
      );
      expect(
        cupListaReferencia(
          usd: 1.1,
          tasa: 437.5,
          metodo: 'REDONDEAR_A_MULT_5_POR_DEFECTO',
        ),
        480,
      );
      expect(
        cupListaReferencia(
          usd: 1.1,
          tasa: 437.5,
          metodo: 'REDONDEAR_A_MULT_5_POR_EXCESO',
        ),
        485,
      );
    });

    test('4 USD por 437,5 son 1750 CUP en los cuatro métodos', () {
      for (final metodo in [
        'NO_REDONDEAR',
        'REDONDEAR_POR_DEFECTO',
        'REDONDEAR_POR_EXCESO',
        'REDONDEAR_A_MULT_5_POR_DEFECTO',
        'REDONDEAR_A_MULT_5_POR_EXCESO',
      ]) {
        expect(
          cupListaReferencia(usd: 4, tasa: 437.5, metodo: metodo),
          1750,
          reason: metodo,
        );
      }
    });

    test('sin tasa no se inventa un CUP (D15)', () {
      expect(cupListaReferencia(usd: 4, tasa: null, metodo: 'NO_REDONDEAR'), isNull);
    });

    test('un método desconocido cae al entero más cercano', () {
      expect(
        cupListaReferencia(usd: 1.1, tasa: 437.5, metodo: 'OTRO'),
        481,
      );
      expect(cupListaReferencia(usd: 1.1, tasa: 437.5, metodo: ''), 481);
    });
  });

  group('Vista previa del ajuste porcentual', () {
    test('+10 % calcula el USD nuevo y el anterior (S14)', () {
      final preview = previsualizarAjustePorcentaje([_item(1, 4)], 10);
      expect(preview.puedeConfirmar, isTrue);
      expect(preview.filas.single.usdNuevo, 4.4);
      expect(preview.filas.single.item.usd, 4);
      expect(preview.afectados, 1);
    });

    test('-100 % se rechaza completo (S15)', () {
      final preview = previsualizarAjustePorcentaje([_item(1, 4)], -100);
      expect(preview.puedeConfirmar, isFalse);
      expect(preview.error, isNotNull);
      expect(preview.filas, isEmpty);
    });

    test('un resultado <= 0 bloquea el lote', () {
      final preview = previsualizarAjustePorcentaje(
        [_item(1, 0.01), _item(2, 4)],
        -99.9,
      );
      expect(preview.hayInvalidas, isTrue);
      expect(preview.puedeConfirmar, isFalse);
    });

    test('un porcentaje no numérico no rompe la vista previa', () {
      final preview = previsualizarAjustePorcentaje([_item(1, 4)], double.nan);
      expect(preview.puedeConfirmar, isFalse);
      expect(preview.error, isNotNull);
    });

    test('las filas sin cambio se ocultan de la vista previa', () {
      final preview = previsualizarAjustePorcentaje(
        [_item(1, 4), _item(2, 4)],
        0,
      );
      expect(preview.afectados, 2);
      expect(preview.filasVisibles, isEmpty);
    });
  });

  group('Historial por lote', () {
    PriceListEvent evento(int id, String? lote, DateTime fecha) =>
        PriceListEvent(
          id: id,
          accion: 'ajuste_masivo',
          origen: 'admin',
          idLote: lote,
          createdAt: fecha,
          valorAnterior: const {'usd': 4},
          valorNuevo: const {'usd': 4.4, 'porcentaje': 10},
        );

    test('agrupa los eventos del mismo id_lote y respeta el orden', () {
      final ahora = DateTime(2026, 12, 10, 12);
      final grupos = agruparEventosPorLote([
        evento(3, 'lote-a', ahora),
        evento(2, 'lote-b', ahora.subtract(const Duration(minutes: 1))),
        evento(1, 'lote-a', ahora.subtract(const Duration(minutes: 2))),
        evento(4, null, ahora.subtract(const Duration(minutes: 3))),
      ]);

      expect(grupos, hasLength(3));
      expect(grupos.first.idLote, 'lote-a');
      expect(grupos.first.eventos, hasLength(2));
      expect(grupos.first.esLote, isTrue);
      expect(grupos[1].idLote, 'lote-b');
      expect(grupos.last.idLote, isNull);
      expect(grupos.last.esLote, isFalse);
    });

    test('el detalle legible sale del valor anterior y nuevo', () {
      final eventoUnico = evento(1, 'lote-a', DateTime(2026, 12, 10));
      expect(eventoUnico.usdAnterior, 4);
      expect(eventoUnico.usdNuevo, 4.4);
      expect(eventoUnico.porcentaje, 10);
      expect(eventoUnico.accionLegible, 'Ajuste porcentual');
    });

    test('filtra la página por usuario y por TPV', () {
      const eventos = [
        PriceListEvent(
          id: 1,
          accion: 'asignar_tpv',
          origen: 'admin',
          idTpv: 7,
          uuidUsuario: 'aaaa-1111',
        ),
        PriceListEvent(
          id: 2,
          accion: 'cambiar_precio',
          origen: 'admin',
          idProducto: 3,
          uuidUsuario: 'bbbb-2222',
        ),
        PriceListEvent(
          id: 3,
          accion: 'asignar_tpv',
          origen: 'admin',
          idTpv: 9,
          uuidUsuario: 'aaaa-1111',
        ),
      ];

      expect(filtrarEventos(eventos, idTpv: 7).single.id, 1);
      expect(filtrarEventos(eventos, uuidUsuario: 'aaaa').map((e) => e.id), [1, 3]);
      expect(
        filtrarEventos(eventos, uuidUsuario: 'aaaa', idTpv: 9).single.id,
        3,
      );
      expect(filtrarEventos(eventos), hasLength(3));
    });
  });
}
