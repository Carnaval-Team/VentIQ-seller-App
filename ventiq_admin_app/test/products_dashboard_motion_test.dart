// Fase 3 del plan de animaciones: dashboard de productos.
//
// Dos capas, porque la pantalla no se puede montar en un test:
//  1. **Contrato estructural** sobre `products_dashboard_screen.dart`, leído
//     como texto igual que `motion_contract_test.dart`. La pantalla pide datos
//     a Supabase en `initState` (`PermissionsService`, `ProductsAnalyticsService`),
//     así que `pumpWidget` de la pantalla exigiría red y credenciales.
//  2. **Comportamiento** del kit con la misma composición que usa la pantalla:
//     la rejilla de KPI y el tope de ocho filas de la tabla de alertas.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/widgets/motion/motion.dart';

/// Ruta relativa a `ventiq_admin_app` (`flutter test` corre desde ahí).
const String _ruta = 'lib/screens/products_dashboard_screen.dart';

String _fuente() {
  final archivo = File(_ruta);
  expect(
    archivo.existsSync(),
    isTrue,
    reason: 'no existe $_ruta (¿el test corre desde ventiq_admin_app?)',
  );
  return archivo.readAsStringSync();
}

/// Cuerpo de un método o clase por conteo de llaves, desde su firma.
///
/// Solo se usa con firmas **sin parámetros con nombre** (si no, la primera
/// llave sería la de la lista de parámetros). Las interpolaciones `'${...}'`
/// van balanceadas, así que no descuadran el conteo.
String _cuerpo(String fuente, String firma) {
  final inicio = fuente.indexOf(firma);
  expect(inicio, isNot(-1), reason: 'no se encontró "$firma" en $_ruta');
  final desde = fuente.indexOf('{', inicio);
  var profundidad = 0;
  for (var i = desde; i < fuente.length; i++) {
    if (fuente[i] == '{') profundidad++;
    if (fuente[i] == '}') {
      profundidad--;
      if (profundidad == 0) return fuente.substring(desde, i + 1);
    }
  }
  fail('llaves desbalanceadas en "$firma"');
}

/// Monta el widget bajo `MaterialApp` y un `MediaQuery` propio: el que trae
/// `WidgetsApp` viene de la vista y no se puede sobrescribir desde fuera.
Widget _app(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: disableAnimations),
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
}

/// Opacidades de los `Reveal` del grupo, en orden de árbol.
List<double> _opacidades(WidgetTester tester) {
  return tester
      .widgetList<FadeTransition>(
        find.descendant(
          of: find.byType(RevealGroup),
          matching: find.byType(FadeTransition),
        ),
      )
      .map((fade) => fade.opacity.value)
      .toList();
}

void main() {
  group('rejilla de KPI', () {
    test('cada tarjeta va en un Reveal y la cifra cuenta con CountUp', () {
      final fuente = _fuente();

      // Un controller para las cuatro tarjetas, no uno por tarjeta.
      expect(fuente, contains('RevealGroup('));
      expect(
        fuente,
        contains('Reveal(index: i, child: cards[i])'),
        reason: 'la rejilla no envuelve cada tarjeta en un Reveal con su '
            'índice: el escalonado saldría plano',
      );

      expect(
        fuente,
        contains('final cifra = numericValue != null && formatValue != null'),
        reason: '_kpiCard no distingue entre cifra contable y texto',
      );
      expect(fuente, contains('? CountUp('));
      expect(
        fuente,
        contains('String Function(double)? formatValue'),
        reason: 'la pantalla tiene que conservar su formato al contar',
      );
    });

    testWidgets('las cuatro tarjetas entran y aterrizan opacas', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          RevealGroup(
            count: 4,
            child: Row(
              children: [
                for (var i = 0; i < 4; i++)
                  Expanded(child: Reveal(index: i, child: Text('kpi $i'))),
              ],
            ),
          ),
        ),
      );

      // Primer frame: todavía no se ha revelado ninguna.
      expect(_opacidades(tester).first, 0.0);

      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
      expect(_opacidades(tester), everyElement(1.0));
    });

    testWidgets('con movimiento reducido están opacas en el primer frame', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          RevealGroup(
            count: 4,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 4; i++)
                  Reveal(index: i, child: Text('kpi $i')),
              ],
            ),
          ),
          disableAnimations: true,
        ),
      );

      expect(_opacidades(tester), everyElement(1.0));
    });
  });

  group('gráficos', () {
    test('la dona y las barras del top se dibujan con ChartReveal', () {
      final fuente = _fuente();

      expect(
        _cuerpo(fuente, 'Widget _buildCategoryPanel()'),
        contains('ChartReveal('),
        reason: 'la dona aparece de golpe: falta ChartReveal',
      );

      final dona = _cuerpo(fuente, 'List<PieChartSectionData> _pieSections(');
      expect(
        dona,
        matches(RegExp(r'value:\s*base \*')),
        reason: 'las secciones no multiplican su valor por t',
      );
      expect(
        dona,
        matches(RegExp(r'radius:\s*46 \* t')),
        reason: 'fl_chart reparte los ángulos por proporción: sin animar el '
            'radio la dona no se abre',
      );

      final panel = _cuerpo(fuente, 'Widget _buildTopProductsPanel()');
      expect(panel, contains('ChartReveal('));
      expect(panel, contains('BarChart('));

      final barras = _cuerpo(fuente, 'BarChartData _barrasTopProductos(');
      expect(
        barras,
        matches(RegExp(r'toY:\s*\(\(productos\[i\]')),
        reason: 'las barras no crecen desde 0 con el valor real por t',
      );
      expect(barras, contains('* t'));
      expect(
        barras,
        contains('final techo = maximo <= 0 ? 1.0 : maximo * 1.15;'),
        reason: 'el techo tiene que salir de los valores reales: si se '
            'calcula con los ya escalados, las barras nacen a su altura final',
      );
    });
  });

  group('tabla de alertas', () {
    test('como máximo ocho filas entran escalonadas', () {
      final fuente = _fuente();

      expect(fuente, contains('_filasEscalonadasAlerta = 8'));
      expect(
        fuente,
        contains('if (indice < _filasEscalonadasAlerta)'),
        reason: 'la tabla escalona todas las filas: una cascada de doce se '
            'siente como una pausa',
      );
      expect(fuente, contains('return Reveal(index: indice, child: fila);'));
      expect(
        fuente,
        contains('return fila;'),
        reason: 'las filas a partir de la novena tienen que pintarse sin '
            'Reveal, visibles desde el primer frame',
      );
      expect(
        fuente,
        matches(RegExp(r'RevealGroup\(\s*count:\s*_filasEscalonadasAlerta,')),
        reason: 'el grupo tiene que contar solo las filas escalonadas',
      );
    });

    testWidgets('la novena fila ya está opaca en el primer frame', (
      tester,
    ) async {
      // Misma composición que `_filaAlerta`: las ocho primeras con Reveal, el
      // resto sueltas.
      await tester.pumpWidget(
        _app(
          RevealGroup(
            count: 8,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 12; i++)
                  if (i < 8)
                    Reveal(index: i, child: Text('fila $i'))
                  else
                    Text('fila $i'),
              ],
            ),
          ),
        ),
      );

      // Ninguna de las cuatro últimas se anima: no hay fade que las envuelva.
      expect(_opacidades(tester).length, 8);
      expect(find.text('fila 11'), findsOneWidget);
      expect(
        _opacidades(tester).last,
        lessThan(1.0),
        reason: 'la fila ocho debe seguir entrando; solo la novena y '
            'siguientes se ahorran la cascada',
      );

      await tester.pump(MotionTokens.reveal + MotionTokens.staggerCap);
      expect(_opacidades(tester), everyElement(1.0));
    });
  });

  group('matriz BCG', () {
    test('anima scale y opacidad, y escalona por importancia', () {
      final fuente = _fuente();

      final burbuja = _cuerpo(fuente, 'class _BurbujaBcgState');
      expect(burbuja, contains('AnimatedScale('));
      expect(burbuja, contains('AnimatedOpacity('));
      expect(
        burbuja,
        contains('prefersReducedMotion'),
        reason: 'la burbuja no consulta la preferencia de accesibilidad',
      );
      expect(
        burbuja,
        contains('MotionTokens.stagger * widget.orden'),
        reason: 'el escalonado no sale del token de stagger',
      );
      expect(
        burbuja,
        contains('MotionTokens.staggerCap'),
        reason: 'sin tope, una matriz de cuarenta SKU tarda cuarenta escalones',
      );

      // La posición se fija una vez: si se animara `left`/`top`, la burbuja
      // se saldría de su cuadrante y el layout se recalcularía por frame.
      expect(fuente, contains('return Positioned('));
      expect(fuente, isNot(contains('AnimatedPositioned')));
      expect(fuente, isNot(contains('PositionedTransition')));

      // Importancia = volumen de ventas, no el orden de la lista.
      final orden = _cuerpo(fuente, 'List<int> _ordenPorImportancia(');
      expect(orden, contains('_volumenBcg'));
      expect(
        _cuerpo(fuente, 'double _volumenBcg('),
        contains("producto['valor_ventas']"),
        reason: 'la importancia tiene que salir del volumen de ventas que '
            'devuelve get_bcg_productos_sin_log',
      );
    });
  });

  group('resumen y estrategia', () {
    test('el resumen entra por grupos y la estrategia también', () {
      final fuente = _fuente();
      expect(
        _cuerpo(fuente, 'Widget _buildResumenTab()'),
        contains('RevealGroup('),
      );
      final estrategia = _cuerpo(fuente, 'Widget _buildEstrategiaTab()');
      expect(estrategia, contains('RevealGroup('));
      expect(estrategia, contains('Reveal(index: 0, child: _buildAiSummaryCard())'));
    });

    test('mientras carga no hay cifras, solo formas', () {
      final fuente = _fuente();

      expect(
        fuente,
        contains('bool _isLoadingResumen'),
        reason: 'el resumen no tiene bandera de carga propia',
      );

      final carga = _cuerpo(fuente, 'Future<void> _loadDashboardData()');
      expect(carga, contains('_isLoadingResumen = true'));
      expect(carga, contains('_isLoadingResumen = false'));

      final resumen = _cuerpo(fuente, 'Widget _buildResumenTab()');
      expect(
        resumen,
        contains('if (_isLoadingResumen && _kpis.isEmpty)'),
        reason: 'el esqueleto tiene que mostrarse solo cuando no hay datos',
      );

      final esqueleto = _cuerpo(fuente, 'Widget _buildResumenSkeleton()');
      expect(esqueleto, contains('SkeletonScope('));
      expect(esqueleto, contains('SkeletonPanel('));
      expect(
        esqueleto,
        isNot(contains('_kpiCard(')),
        reason: 'el esqueleto no puede pintar tarjetas con cifras',
      );
      expect(
        esqueleto,
        isNot(contains('Text(')),
        reason: 'mientras carga no hay ni ceros ni guiones, solo formas',
      );
    });
  });

  group('pestañas', () {
    test('la pestaña activa lleva un indicador animado propio', () {
      final fuente = _fuente();

      final tabs = _cuerpo(fuente, 'Widget _buildTabs()');
      expect(tabs, contains('indicatorColor: Colors.transparent'));
      expect(tabs, contains('_tabConIndicador'));

      final indicador = _cuerpo(fuente, 'Widget _tabConIndicador(');
      expect(indicador, contains('AnimatedScale('));
      expect(indicador, contains('MotionTokens.panel'));
      expect(
        indicador,
        contains('SizedBox('),
        reason: 'el hueco reservado evita que las pestañas se desplacen al '
            'cambiar de una a otra',
      );
      expect(
        indicador,
        isNot(contains('AnimatedContainer(')),
        reason: 'el subrayado crece por escala: animar width sería una '
            'propiedad de layout',
      );
    });

    test('la pestaña visitada no repite su entrada', () {
      final fuente = _fuente();
      expect(fuente, contains('AutomaticKeepAliveClientMixin'));
      expect(
        fuente,
        contains('_MantenerPestanaViva(child: _buildResumenTab())'),
        reason: 'sin keep-alive, volver a una pestaña repetiría su entrada',
      );
      expect(fuente, contains('_MantenerPestanaViva(child: _buildEstrategiaTab())'));
    });
  });

  group('contrato del kit', () {
    test('la pantalla no escribe tiempos de movimiento a mano', () {
      final fuente = _fuente();
      final duracionAMano = RegExp(
        r'(?:duration|transitionDuration|reverseTransitionDuration|'
        r'animationDuration)\s*:\s*(?:const\s+)?Duration\(\s*'
        r'(?:milliseconds|microseconds)\s*:',
      );
      expect(
        duracionAMano.hasMatch(fuente),
        isFalse,
        reason: 'las duraciones salen de MotionTokens, no de la pantalla',
      );
      expect(
        fuente,
        isNot(contains('AnimatedSize')),
        reason: 'el kit no anima tamaño: mueve el layout de los vecinos',
      );
      expect(fuente, contains('MotionTokens.'));
    });
  });
}
