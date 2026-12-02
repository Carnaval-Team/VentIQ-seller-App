// Modelos de la billetera de puntos.
//
// Lo que se prueba aquí es la traducción servidor → pantalla, no la regla de
// negocio: los puntos, topes y permisos los decide PostgreSQL. Si estos tests
// pasan y el servidor dice otra cosa, manda el servidor.
import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/puntos.dart';

void main() {
  group('PuntosRegla.etiqueta', () {
    PuntosRegla regla({
      double? porUnidad,
      int? fijos,
      double? minimo,
    }) {
      return PuntosRegla(
        id: 1,
        idTienda: 4,
        idProducto: 17,
        puntosPorUnidad: porUnidad,
        puntosFijos: fijos,
        minimoUnidades: minimo,
        denominacion: 'Gasolina regular',
      );
    }

    test('0.2 por unidad se lee como «1 punto cada 5 unidades»', () {
      expect(regla(porUnidad: 0.2).etiqueta, '1 punto cada 5 unidades');
    });

    test('1 por unidad no inventa una razón', () {
      expect(regla(porUnidad: 1).etiqueta, '1 punto cada 1 unidad');
    });

    test('2 por unidad se muestra proporcional, no como razón', () {
      expect(regla(porUnidad: 2).etiqueta, '2 puntos por unidad');
    });

    test('puntos fijos por línea', () {
      expect(regla(fijos: 10).etiqueta, '10 puntos fijos por línea');
    });

    test('un punto fijo va en singular', () {
      expect(regla(fijos: 1).etiqueta, '1 punto fijo por línea');
    });

    test('el mínimo se añade al final', () {
      expect(
        regla(porUnidad: 0.2, minimo: 5).etiqueta,
        '1 punto cada 5 unidades · mínimo 5',
      );
    });

    test('una regla sin valores no dice que da puntos', () {
      final sinValores = regla();
      expect(sinValores.daPuntos, isFalse);
      expect(sinValores.etiqueta, 'Sin puntos');
    });
  });

  group('PuntosRegla.ratioPuntosYUnidades', () {
    test('convierte 0.2 en (1, 5) sin arrastrar error de coma flotante', () {
      final r = PuntosRegla(
        id: 1,
        idTienda: 1,
        idProducto: 1,
        puntosPorUnidad: 0.2,
        denominacion: 'x',
      );
      expect(r.ratioPuntosYUnidades, (1, 5));
    });

    test('0.5 es 1 punto cada 2', () {
      final r = PuntosRegla(
        id: 1,
        idTienda: 1,
        idProducto: 1,
        puntosPorUnidad: 0.5,
        denominacion: 'x',
      );
      expect(r.ratioPuntosYUnidades, (1, 2));
    });

    test('sin puntos por unidad cae a (1, 1), nunca a división por cero', () {
      final r = PuntosRegla(
        id: 1,
        idTienda: 1,
        idProducto: 1,
        puntosFijos: 5,
        denominacion: 'x',
      );
      expect(r.ratioPuntosYUnidades, (1, 1));
    });
  });

  group('fromJson', () {
    test('una regla con nulos no revienta', () {
      final r = PuntosRegla.fromJson({
        'id': 3,
        'id_tienda': 4,
        'id_producto': 17,
        'denominacion': 'Producto',
        'puntos_por_unidad': null,
        'puntos_fijos': null,
      });
      expect(r.id, 3);
      expect(r.daPuntos, isFalse);
    });

    test('el pasivo parsea los mapas por origen y por tipo', () {
      final p = PuntosPasivo.fromJson({
        'ok': true,
        'emitidos': 120,
        'canjeados': 30,
        'saldo_vivo': 90,
        'valor_usd_vivo': 18.0,
        'valor_punto_usd': 0.2,
        'usuarios_con_saldo': 4,
        'por_origen': {'ventiq_venta': 100, 'admin': 20},
        'por_tipo': {'acumulacion': 120},
      });

      expect(p.ok, isTrue);
      expect(p.saldoVivo, 90);
      expect(p.porOrigen['ventiq_venta'], 100);
      expect(p.porTipo['acumulacion'], 120);
    });

    test('un pasivo sin permiso conserva el motivo', () {
      final p = PuntosPasivo.fromJson({'ok': false, 'motivo': 'sin_permiso'});
      expect(p.ok, isFalse);
      expect(p.motivo, 'sin_permiso');
    });
  });

  group('PuntosConfig', () {
    test('la etiqueta de valor se lee sin ambigüedad', () {
      const c = PuntosConfig(
        activo: true,
        valorPuntoUsd: 0.2,
        vigenciaDias: 365,
        maxPuntosPorVenta: 5000,
        reclamoVigenciaHoras: 72,
        canjeTokenSegundos: 120,
      );
      expect(c.etiquetaValor, '1 punto = 0.20 USD');
      expect(c.valorDe(100), 20.0);
    });
  });

  group('ResultadoPuntos.mensaje', () {
    test('traduce los motivos del servidor', () {
      expect(
        const ResultadoPuntos(ok: false, motivo: 'sin_permiso').mensaje,
        'No tienes permiso para administrar esta tienda',
      );
      expect(
        const ResultadoPuntos(ok: false, motivo: 'producto_ajeno_a_la_tienda')
            .mensaje,
        'El producto no pertenece a esta tienda',
      );
    });

    test('un motivo desconocido se muestra tal cual en vez de ocultarse', () {
      expect(
        const ResultadoPuntos(ok: false, motivo: 'algo_nuevo_del_servidor')
            .mensaje,
        'algo_nuevo_del_servidor',
      );
    });
  });
}
