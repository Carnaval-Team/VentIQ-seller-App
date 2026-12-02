import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/combustible.dart';
import 'package:ventiq_admin_app/models/combustible_liquidacion.dart';
import 'package:ventiq_admin_app/screens/inventario/combustibles_tab.dart';
import 'package:ventiq_admin_app/utils/combustible_liquidacion.dart';
import 'package:ventiq_admin_app/utils/formato_combustible.dart';

/// Contrato de la pestaña Combustibles (fase 5, solo lectura).
///
/// El primer fixture es la respuesta **real** de
/// `select public.fn_combustible_resumen(4, null, null)` en `newa`
/// (tienda 4, GASOLINA, sin isotanques y con histórico sin tanque). El segundo
/// usa la forma exacta que arma `iso_json` en la función SQL para poder probar
/// las filas por isotanque sin escribir datos en la base.
void main() {
  const respuestaRealTienda4 =
      '{"desde":null,"hasta":null,"totales":{"valor":0,"mermado":0,'
      '"vendido":0,"recibido":0,"descuadre":365888,"sin_asignar":1,'
      '"mermado_total":0,"vendido_total":0,"recibido_total":0,'
      '"sin_asignar_total":1},"id_tienda":4,"productos":[{"um":"L",'
      '"sku":"COM-GA-01803","valor":0,"mermado":0,"vendido":0,'
      '"producto":"GASOLINA","recibido":0,"descuadre":365888,'
      '"isotanques":[],"stock_real":365888,"id_producto":9,"sin_asignar":1,'
      '"mermado_total":0,"vendido_total":0,"recibido_total":0,'
      '"precio_promedio":0.6,"sin_asignar_total":1,"existencia_teorica":0}]}';

  const respuestaConIsotanques =
      '{"id_tienda":4,"desde":"2026-11-01","hasta":"2026-11-30",'
      '"totales":{"recibido":600,"vendido":120,"mermado":5,"valor":285,'
      '"descuadre":0,"sin_asignar":0,"recibido_total":600,'
      '"vendido_total":120,"mermado_total":5,"sin_asignar_total":0},'
      '"productos":[{"id_producto":9,"producto":"GASOLINA",'
      '"sku":"COM-GA-01803","um":"L","precio_promedio":0.6,'
      '"stock_real":475,"existencia_teorica":475,"descuadre":0,"valor":285,'
      '"recibido":600,"vendido":120,"mermado":5,"recibido_total":600,'
      '"vendido_total":120,"mermado_total":5,"sin_asignar":0,'
      '"sin_asignar_total":0,"isotanques":['
      '{"isotanque":"T-01","inicial":0,"recibido":400,"mermado":5,'
      '"vendido":95,"inicial_total":0,"recibido_total":400,'
      '"mermado_total":5,"vendido_total":95,"existencia_teorica":300,'
      '"valor":180},'
      '{"isotanque":"T-02","inicial":0,"recibido":200,"mermado":0,'
      '"vendido":25,"inicial_total":0,"recibido_total":200,'
      '"mermado_total":0,"vendido_total":25,"existencia_teorica":175,'
      '"valor":105}]}]}';

  group('parseo del jsonb real de fn_combustible_resumen', () {
    test('tienda 4: GASOLINA sin isotanques, descuadre y sin asignar', () {
      final json = jsonDecode(respuestaRealTienda4) as Map<String, dynamic>;
      final resumen = CombustibleResumen.fromJson(json);

      expect(resumen.idTienda, 4);
      expect(resumen.desde, isNull);
      expect(resumen.hasta, isNull);
      expect(resumen.vacio, isFalse);
      expect(resumen.totales.descuadre, 365888);
      expect(resumen.totales.sinAsignar, 1);
      expect(resumen.totales.sinAsignarTotal, 1);

      final gasolina = resumen.productos.single;
      expect(gasolina.idProducto, 9);
      expect(gasolina.producto, 'GASOLINA');
      expect(gasolina.sku, 'COM-GA-01803');
      expect(gasolina.um, 'L');
      expect(gasolina.precioPromedio, 0.6);
      expect(gasolina.stockReal, 365888);
      expect(gasolina.existenciaTeorica, 0);
      expect(gasolina.descuadre, 365888);
      expect(gasolina.isotanques, isEmpty);
      expect(gasolina.sinAsignar, 1);
      expect(gasolina.tieneDescuadre, isTrue);
      expect(gasolina.tieneSinAsignar, isTrue);
    });

    test('isotanques con la forma de iso_json', () {
      final json = jsonDecode(respuestaConIsotanques) as Map<String, dynamic>;
      final resumen = CombustibleResumen.fromJson(json);
      final producto = resumen.productos.single;

      expect(producto.isotanques, hasLength(2));
      final t01 = producto.isotanques.first;
      expect(t01.isotanque, 'T-01');
      expect(t01.recibido, 400);
      expect(t01.vendido, 95);
      expect(t01.mermado, 5);
      expect(t01.existenciaTeorica, 300);
      expect(t01.valor, 180);

      // La suma de los isotanques es lo que pinta la fila Total.
      final sumaExistencia = producto.isotanques
          .map((i) => i.existenciaTeorica)
          .reduce((a, b) => a + b);
      expect(sumaExistencia, producto.existenciaTeorica);
      expect(producto.tieneDescuadre, isFalse);
      expect(producto.tieneSinAsignar, isFalse);
    });

    test('fromJson defensivo: textos numéricos, nulls y listas ausentes', () {
      final resumen = CombustibleResumen.fromJson({
        'id_tienda': null,
        'productos': null,
        'totales': null,
      });
      expect(resumen.idTienda, isNull);
      expect(resumen.productos, isEmpty);
      expect(resumen.totales.valor, 0);
      expect(resumen.vacio, isTrue);

      final producto = CombustibleProducto.fromJson({
        'id_producto': '12',
        'producto': null,
        'sku': null,
        'um': null,
        'precio_promedio': '0.75',
        'recibido': '12.5',
        'descuadre': null,
        'isotanques': null,
      });
      expect(producto.idProducto, 12);
      expect(producto.producto, '');
      expect(producto.precioPromedio, 0.75);
      expect(producto.recibido, 12.5);
      expect(producto.descuadre, 0);
      expect(producto.um, '');
      expect(producto.isotanques, isEmpty);
    });

    test('fn_combustible_detalle: movimientos y autor', () {
      final detalle = CombustibleDetalle.fromJson({
        'id_tienda': 4,
        'id_producto': 9,
        'producto': 'GASOLINA',
        'sku': 'COM-GA-01803',
        'um': 'L',
        'isotanque': 'T-01',
        'desde': '2026-11-01',
        'hasta': '2026-11-30',
        'movimientos': [
          {
            'fecha': '2026-11-20T14:03:11.123456+00:00',
            'orden': 401,
            'tipo': 'recepcion',
            'cantidad': 60.5,
            'id_operacion': 401,
            'id_compra_linea': 88,
            'nota': null,
            'created_by': null,
            'autor': 'Ana Pérez',
            'cancelada': false,
          },
          {
            'fecha': '2026-11-21T09:00:00+00:00',
            'orden': 402,
            'tipo': 'venta',
            'cantidad': 10,
            'id_operacion': 402,
            'id_compra_linea': null,
            'nota': null,
            'created_by': null,
            'autor': null,
            'cancelada': false,
          },
        ],
      });
      expect(detalle.isotanque, 'T-01');
      expect(detalle.movimientos, hasLength(2));
      expect(detalle.movimientos.first.tipo, 'recepcion');
      expect(detalle.movimientos.first.cantidad, 60.5);
      expect(detalle.movimientos.first.autor, 'Ana Pérez');
      expect(detalle.movimientos.last.autor, '');
    });
  });

  group('formato de cifras', () {
    test('cantidades siempre con unidad', () {
      expect(formatearCantidadCombustible(1800), '1,800 L');
      expect(formatearCantidadCombustible(15.5), '15.5 L');
      expect(formatearCantidadCombustible(15.5, 'gal'), '15.5 gal');
      expect(formatearCantidadCombustible(15.5, '  '), '15.5');
      expect(unidadCombustibleDe(null), 'L');
      expect(unidadCombustibleDe(' gal '), 'gal');
    });

    test('valor con la moneda del costo promedio', () {
      expect(formatearValorCombustible(2520), '2,520.00 USD');
      expect(formatearValorCombustible(0), '0.00 USD');
      expect(formatearValorCombustible(0.6), '0.60 USD');
    });

    test('descuadre: se oculta solo cuando es cero', () {
      expect(
        textoDescuadreCombustible(
          descuadre: 0,
          stockReal: 100,
          existenciaTeorica: 100,
        ),
        isNull,
      );
      final texto = textoDescuadreCombustible(
        descuadre: 30,
        stockReal: 130,
        existenciaTeorica: 100,
      );
      expect(texto, isNotNull);
      expect(texto, contains('Descuadre de 30 L'));
      expect(texto, contains('existencia real (130 L)'));
      expect(texto, contains('isotanques (100 L)'));
    });

    test('sin asignar: alerta de periodo y de histórico', () {
      expect(textoSinAsignarCombustible(periodo: 0, total: 0), isNull);

      final conPeriodo = textoSinAsignarCombustible(periodo: 4, total: 9);
      expect(conPeriodo, contains('4 L vendidos sin isotanque en el periodo'));
      expect(conPeriodo, contains('9 L en total'));

      final soloHistorico = textoSinAsignarCombustible(periodo: 0, total: 9);
      expect(soloHistorico, contains('9 L vendidos sin isotanque.'));
      expect(soloHistorico, isNot(contains('en el periodo')));
    });
  });

  group('periodo', () {
    final ahora = DateTime(2026, 11, 28);

    test('el mes en curso es el periodo por defecto', () {
      final rango = rangoDePeriodoCombustible(
        periodo: PeriodoCombustible.esteMes,
        ahora: ahora,
      );
      expect(rango.desde, DateTime(2026, 11, 1));
      expect(rango.hasta, DateTime(2026, 11, 30));
      expect(
        etiquetaDePeriodoCombustible(PeriodoCombustible.esteMes),
        'Este mes',
      );
    });

    test('mes anterior cruza el año', () {
      final rango = rangoDePeriodoCombustible(
        periodo: PeriodoCombustible.mesAnterior,
        ahora: DateTime(2026, 1, 15),
      );
      expect(rango.desde, DateTime(2025, 12, 1));
      expect(rango.hasta, DateTime(2025, 12, 31));
    });

    test('rango personalizado normaliza un rango invertido', () {
      final rango = rangoDePeriodoCombustible(
        periodo: PeriodoCombustible.personalizado,
        ahora: ahora,
        inicioPersonalizado: DateTime(2026, 11, 20, 23, 59),
        finPersonalizado: DateTime(2026, 11, 2, 8),
      );
      expect(rango.desde, DateTime(2026, 11, 2));
      expect(rango.hasta, DateTime(2026, 11, 20));
      expect(
        etiquetaDePeriodoCombustible(
          PeriodoCombustible.personalizado,
          inicioPersonalizado: rango.desde,
          finPersonalizado: rango.hasta,
        ),
        '02/11/2026 – 20/11/2026',
      );
    });
  });

  group('pestaña dinámica del Inventario', () {
    test('sin combustibles no hay quinta pestaña', () {
      final tabs = tabsInventario(tieneCombustibles: false, angosto: false);
      expect(tabs, hasLength(4));
      expect(tabs.map((t) => t.text), [
        'Dashboard',
        'Stock',
        'Movimientos',
        'Almacenes',
      ]);
    });

    test('con combustibles la pestaña va al final con su icono', () {
      final tabs = tabsInventario(tieneCombustibles: true, angosto: false);
      expect(tabs, hasLength(5));
      expect(tabs.last.text, 'Combustibles');
      final icono = tabs.last.icon;
      expect(icono, isA<Icon>());
      expect((icono as Icon).icon, Icons.local_gas_station);

      final angosto = tabsInventario(tieneCombustibles: true, angosto: true);
      expect((angosto.last.icon as Icon).size, 16);
      final amplio = tabsInventario(tieneCombustibles: true, angosto: false);
      expect((amplio.last.icon as Icon).size, 18);
    });
  });

  group('acciones por isotanque', () {
    CombustibleLiquidacionPreview preview({
      required String isotanque,
      required bool puedeLiquidar,
      String? motivo,
      int yaLiquidadas = 0,
    }) {
      return CombustibleLiquidacionPreview.fromJson({
        'isotanque': isotanque,
        'puede_liquidar': puedeLiquidar,
        'motivo_no_liquidable': motivo,
        'ordenes_ya_liquidadas': [
          for (var i = 0; i < yaLiquidadas; i++)
            {'id_operacion_venta': 400 + i, 'id_liquidacion': 70 + i},
        ],
      });
    }

    test('la decisión de liquidar se resuelve por isotanque', () {
      final t01 = EstadoLiquidacionIsotanque(
        isotanque: 'T-01',
        preview: preview(isotanque: 'T-01', puedeLiquidar: true),
      );
      final t02 = EstadoLiquidacionIsotanque(
        isotanque: 'T-02',
        preview: preview(
          isotanque: 'T-02',
          puedeLiquidar: false,
          motivo: 'NO_HAY_ORDENES',
        ),
      );

      // Cada card pasa un único estado: la de T-01 no puede habilitar T-02.
      final d01 = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: [t01],
        comprobando: false,
      );
      final d02 = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: [t02],
        comprobando: false,
      );

      expect(d01.habilitado, isTrue);
      expect(d01.isotanques, ['T-01']);
      expect(d02.habilitado, isFalse);
      expect(d02.motivo, contains('No hay ventas de este isotanque'));
      expect(d02.motivo, isNot(contains('T-01')));
    });

    test('un tanque ya liquidado deshabilita solo su card y dice cuántas', () {
      final t02 = EstadoLiquidacionIsotanque(
        isotanque: 'T-02',
        preview: preview(
          isotanque: 'T-02',
          puedeLiquidar: false,
          motivo: 'YA_LIQUIDADAS',
          yaLiquidadas: 2,
        ),
      );

      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: [t02],
        comprobando: false,
      );

      expect(decision.habilitado, isFalse);
      expect(decision.motivo, contains('Ya se liquidaron 2 ventas'));
      expect(decision.isotanques, isEmpty);
    });

    test('sin rol de liquidación ningún tanque habilita su botón', () {
      final t01 = EstadoLiquidacionIsotanque(
        isotanque: 'T-01',
        preview: preview(isotanque: 'T-01', puedeLiquidar: true),
      );

      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: false,
        estados: [t01],
        comprobando: false,
      );

      expect(decision.habilitado, isFalse);
      expect(
        decision.motivo,
        'Liquidar necesita rol de gerente, dueño o superadministrador.',
      );
    });
  });
}
