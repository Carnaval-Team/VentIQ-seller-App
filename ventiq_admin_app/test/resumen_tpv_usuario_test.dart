import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/resumen_tpv_usuario.dart';
import 'package:ventiq_admin_app/models/sales.dart';

SalesVendorReport _turno({
  required int id,
  required String uuid,
  String nombre = 'Ana Pérez',
  int estado = 2,
  int tpv = 1,
  String tpvNombre = 'Caja 1',
  String apertura = '2026-12-01T08:00:00',
  String? cierre = '2026-12-01T12:00:00',
  int ventas = 1,
  double efectivo = 10,
  double transferencia = 0,
  double general = 10,
  int productosDif = 1,
  double productos = 1,
  List<Map<String, dynamic>>? desglose,
  double? totalBase,
  String? primera,
  String? ultima,
}) {
  return SalesVendorReport.fromJson({
    'uuid_usuario': uuid,
    'nombres': nombre.split(' ').first,
    'apellidos': nombre.split(' ').skip(1).join(' '),
    'nombre_completo': nombre,
    'id_turno': id,
    'id_tpv': tpv,
    'tpv_nombre': tpvNombre,
    'estado_turno': estado,
    'fecha_apertura': apertura,
    'fecha_cierre': cierre,
    'total_ventas': ventas,
    'total_productos_vendidos': productos,
    'total_dinero_efectivo': efectivo,
    'total_dinero_transferencia': transferencia,
    'total_dinero_general': general,
    'total_importe_ventas': general,
    'productos_diferentes_vendidos': productosDif,
    'primera_venta': primera ?? apertura,
    'ultima_venta': ultima ?? cierre ?? apertura,
    if (desglose != null) 'desglose_monedas': desglose,
    if (totalBase != null) 'total_base': totalBase,
  });
}

Map<String, dynamic> _fila({
  required String moneda,
  required double nativo,
  required double base,
  double? efectivo,
  double? digital,
  double consolidado = 0,
  int operaciones = 1,
}) {
  return {
    'moneda': moneda,
    'operaciones': operaciones,
    'importe_nativo': nativo,
    'importe_base': base,
    'efectivo_nativo': efectivo ?? nativo,
    'digital_nativo': digital ?? 0,
    'moneda_consolidacion': 'CUP',
    'importe_consolidado': consolidado == 0 ? base : consolidado,
  };
}

void main() {
  test('un solo turno se conserva y no cuenta como varios', () {
    final turno = _turno(id: 7, uuid: 'ana');
    final grupo = agruparReportesTpvPorUsuario([turno]).single;
    expect(grupo.variosTurnos, isFalse);
    expect(identical(grupo.resumen, grupo.turnos.single), isTrue);
    expect(grupo.resumen.idTurno, 7);
  });

  test('agrupa por persona y suma cada divisa por su lado', () {
    final anaTemprano = _turno(
      id: 1,
      uuid: 'ana',
      apertura: '2026-12-01T14:00:00',
      cierre: '2026-12-01T18:00:00',
      ventas: 2,
      productosDif: 2,
      productos: 4,
      tpv: 1,
      tpvNombre: 'Caja 1',
      desglose: [
        _fila(moneda: 'CUP', nativo: 100, base: 100, consolidado: 100),
      ],
      totalBase: 100,
    ).copyWith(totalEgresos: 5, egresosPorMoneda: const {'CUP': 5});
    final anaTarde = _turno(
      id: 2,
      uuid: 'ana',
      apertura: '2026-12-01T08:00:00',
      ventas: 1,
      productosDif: 3,
      productos: 1,
      tpv: 2,
      tpvNombre: 'Caja 2',
      estado: 1,
      cierre: null,
      desglose: [
        _fila(
          moneda: 'usd',
          nativo: 10,
          base: 1200,
          digital: 10,
          efectivo: 0,
          consolidado: 1200,
        ),
      ],
      totalBase: 1200,
    ).copyWith(egresosPorMoneda: const {'USD': 2});
    final luis = _turno(
      id: 3,
      uuid: 'luis',
      nombre: 'Luis Mora',
      tpvNombre: 'Caja 3',
    );

    final grupos = agruparReportesTpvPorUsuario([anaTemprano, luis, anaTarde]);

    expect(grupos.map((g) => g.resumen.uuidUsuario), ['ana', 'luis']);
    final ana = grupos.first;
    expect(ana.variosTurnos, isTrue);
    expect(ana.turnos.map((t) => t.idTurno), [2, 1]);
    expect(ana.nombresTpv, ['Caja 2', 'Caja 1']);
    expect(ana.turnosAbiertos, 1);
    expect(ana.resumen.totalVentas, 3);
    expect(ana.resumen.productosDiferentesVendidos, 5);
    expect(ana.resumen.turnoAbierto, isTrue);
    expect(ana.resumen.fechaCierre, isNull);
    expect(ana.resumen.idTurno, isNull);
    expect(ana.resumen.fechaApertura, DateTime.parse('2026-12-01T08:00:00'));
    expect(ana.resumen.egresosPorMoneda['CUP'], 5);
    expect(ana.resumen.egresosPorMoneda['USD'], 2);
    expect(ana.resumen.totalEgresos, 5);
    expect(ana.resumen.totalBase, 1300);

    final cup = ana.resumen.desgloseMonedas.singleWhere(
      (f) => f.moneda == 'CUP',
    );
    final usd = ana.resumen.desgloseMonedas.singleWhere(
      (f) => f.moneda == 'USD',
    );
    expect(cup.importeNativo, 100);
    expect(usd.importeNativo, 10);
    expect(cup.importeConsolidado + usd.importeConsolidado, 1300);
  });

  test('dos filas de la misma divisa se suman y la tasa sale del cociente', () {
    final a = _turno(
      id: 1,
      uuid: 'ana',
      desglose: [_fila(moneda: 'CUP', nativo: 100, base: 100, operaciones: 1)],
    );
    final b = _turno(
      id: 2,
      uuid: 'ana',
      apertura: '2026-12-02T08:00:00',
      cierre: '2026-12-02T12:00:00',
      desglose: [_fila(moneda: 'CUP', nativo: 50, base: 50, operaciones: 2)],
    );
    final fila = agruparReportesTpvPorUsuario([
      a,
      b,
    ]).single.resumen.desgloseMonedas.single;
    expect(fila.importeNativo, 150);
    expect(fila.operaciones, 3);
    expect(fila.tasaPromedio, 1);
  });

  test(
    'una orden del hueco entre dos turnos no entra; las de cada turno sí',
    () {
      final manana = _turno(id: 10, uuid: 'ana', tpv: 1);
      final tarde = _turno(
        id: 11,
        uuid: 'ana',
        tpv: 1,
        apertura: '2026-12-01T14:00:00',
        cierre: '2026-12-01T18:00:00',
      );
      final rangos = {
        10: const RangoOperacionesTurno(apertura: 100, cierre: 200),
        11: const RangoOperacionesTurno(apertura: 300, cierre: 400),
      };
      final turnos = [manana, tarde];

      bool cae(int id, {int tpv = 1}) => ordenCaeEnAlgunTurno(
        idOperacion: id,
        fechaOperacion: DateTime.parse('2026-12-01T13:00:00'),
        idTpv: tpv,
        turnos: turnos,
        rangosPorTurno: rangos,
      );

      expect(cae(150), isTrue);
      expect(cae(350), isTrue);
      expect(cae(250), isFalse);
      expect(cae(100), isFalse);
      expect(cae(200), isFalse);
      expect(cae(150, tpv: 9), isFalse);
    },
  );

  test('sin rango de ids manda la ventana de cada turno, no el hueco', () {
    final manana = _turno(id: 10, uuid: 'ana');
    final tarde = _turno(
      id: 11,
      uuid: 'ana',
      apertura: '2026-12-01T14:00:00',
      cierre: '2026-12-01T18:00:00',
    );
    final turnos = [manana, tarde];

    bool cae(String hora) => ordenCaeEnAlgunTurno(
      idOperacion: 1,
      fechaOperacion: DateTime.parse(hora),
      idTpv: 1,
      turnos: turnos,
    );

    expect(cae('2026-12-01T10:00:00'), isTrue);
    expect(cae('2026-12-01T13:00:00'), isFalse);
    expect(cae('2026-12-01T15:00:00'), isTrue);
  });

  test('la unión de egresos no repite un id y conserva los de cada turno', () {
    CashDelivery entrega(int id, int turno) => CashDelivery(
      id: id,
      montoEntrega: 1,
      motivoEntrega: '',
      nombreRecibe: '',
      nombreAutoriza: '',
      fechaEntrega: DateTime.parse('2026-12-01T10:00:00'),
      estado: 1,
      idTurno: turno,
      creadoPor: '',
    );

    final unidas = unirEntregasDeTurnos([
      entrega(1, 10),
      entrega(2, 11),
      entrega(1, 10),
    ]);
    expect(unidas.map((e) => e.id), [1, 2]);
  });
}
