import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_admin_app/models/combustible_liquidacion.dart';
import 'package:ventiq_admin_app/utils/combustible_acciones.dart';
import 'package:ventiq_admin_app/utils/combustible_liquidacion.dart';

/// Contrato de la liquidación por isotanque (fase 7).
///
/// El primer fixture es la respuesta **real** de
/// `select public.fn_fdi_liquidacion_combustible_preview(4, 9, 'T-01',
/// '2020-01-01', '2030-12-31', 'creacion')` en `newa`: GASOLINA sin ventas
/// asignadas a ese tanque. El segundo usa la forma exacta que arma la función
/// (`_fdi_combustible_ventas_elegibles` + `jsonb_build_object`) para probar las
/// ramas con órdenes, ventas mixtas y ventas ya liquidadas sin escribir datos en
/// la base.
void main() {
  const respuestaRealSinVentas =
      '{"um":"L","sku":"COM-GA-01803","modo":"creacion","desde":"2020-01-01",'
      '"hasta":"2030-12-31","ordenes":[],"ganancia":0,"producto":"GASOLINA",'
      '"id_tienda":4,"isotanque":"T-01","costo_total":0,"id_producto":9,'
      '"sin_asignar":1,"venta_total":0,"ventas_mixtas":[],'
      '"puede_liquidar":false,"cantidad_ordenes":0,'
      '"motivo_no_liquidable":"NO_HAY_ORDENES","ordenes_ya_liquidadas":[]}';

  const respuestaConOrdenes = '{'
      '"id_tienda":4,"id_producto":9,"producto":"GASOLINA",'
      '"sku":"COM-GA-01803","um":"L","isotanque":"T-01",'
      '"desde":"2026-11-01","hasta":"2026-11-30","modo":"creacion",'
      '"cantidad_ordenes":2,"puede_liquidar":true,'
      '"motivo_no_liquidable":null,"sin_asignar":0,"ventas_mixtas":[],'
      '"ordenes_ya_liquidadas":[],'
      '"venta_total":1800,"costo_total":1080,"ganancia":720,'
      '"ordenes":['
      '{"id_operacion_venta":401,"fecha":"2026-11-20T14:03:11+00:00",'
      '"cantidad_asignada":40,"venta_cup":1200,"costo_cup":720,'
      '"ganancia_cup":480,"es_mixta":false},'
      '{"id_operacion_venta":402,"fecha":"2026-11-22T09:10:00+00:00",'
      '"cantidad_asignada":20,"venta_cup":600,"costo_cup":360,'
      '"ganancia_cup":240,"es_mixta":false}]}';

  const respuestaYaLiquidadas = '{'
      '"id_tienda":4,"id_producto":9,"producto":"GASOLINA","sku":"COM-GA-01803",'
      '"um":"L","isotanque":"T-01","desde":"2026-11-01",'
      '"hasta":"2026-11-30","modo":"creacion","cantidad_ordenes":0,'
      '"ordenes":[],"venta_total":0,"costo_total":0,"ganancia":0,'
      '"sin_asignar":0,"ventas_mixtas":[],"puede_liquidar":false,'
      '"motivo_no_liquidable":"YA_LIQUIDADAS",'
      '"ordenes_ya_liquidadas":['
      '{"id_operacion_venta":401,"id_liquidacion":77},'
      '{"id_operacion_venta":402,"id_liquidacion":77}]}';

  const respuestaVentaMixta = '{'
      '"id_tienda":4,"id_producto":9,"producto":"GASOLINA","sku":"COM-GA-01803",'
      '"um":"L","isotanque":"T-01","desde":"2026-11-01",'
      '"hasta":"2026-11-30","modo":"creacion","cantidad_ordenes":1,'
      '"ordenes":[{"id_operacion_venta":401,'
      '"fecha":"2026-11-20T14:03:11+00:00","cantidad_asignada":10,'
      '"venta_cup":300,"costo_cup":180,"ganancia_cup":120,"es_mixta":true}],'
      '"venta_total":300,"costo_total":180,"ganancia":120,"sin_asignar":0,'
      '"ventas_mixtas":[401],"puede_liquidar":false,'
      '"motivo_no_liquidable":"VENTA_MIXTA","ordenes_ya_liquidadas":[]}';

  CombustibleLiquidacionPreview previewDe(String json) =>
      CombustibleLiquidacionPreview.fromJson(
        jsonDecode(json) as Map<String, dynamic>,
      );

  group('parseo del jsonb real de fn_fdi_liquidacion_combustible_preview', () {
    test('tanque sin ventas: no liquidable y con ventas sin isotanque', () {
      final preview = previewDe(respuestaRealSinVentas);

      expect(preview.idTienda, 4);
      expect(preview.idProducto, 9);
      expect(preview.producto, 'GASOLINA');
      expect(preview.sku, 'COM-GA-01803');
      expect(preview.um, 'L');
      expect(preview.isotanque, 'T-01');
      expect(preview.modo, 'creacion');
      expect(preview.cantidadOrdenes, 0);
      expect(preview.ordenes, isEmpty);
      expect(preview.ventaTotal, 0);
      expect(preview.costoTotal, 0);
      expect(preview.ganancia, 0);
      expect(preview.sinAsignar, 1);
      expect(preview.puedeLiquidar, isFalse);
      expect(preview.motivoNoLiquidable, 'NO_HAY_ORDENES');
      expect(preview.tieneSinAsignar, isTrue);
      expect(preview.tieneVentasMixtas, isFalse);
      expect(preview.tieneYaLiquidadas, isFalse);
    });

    test('ventas asignadas: cifras y ordenes del servidor', () {
      final preview = previewDe(respuestaConOrdenes);

      expect(preview.cantidadOrdenes, 2);
      expect(preview.puedeLiquidar, isTrue);
      expect(preview.motivoNoLiquidable, isNull);
      expect(preview.ventaTotal, 1800);
      expect(preview.costoTotal, 1080);
      expect(preview.ganancia, 720);
      expect(preview.ordenes, hasLength(2));

      final primera = preview.ordenes.first;
      expect(primera.idOperacionVenta, 401);
      expect(primera.cantidadAsignada, 40);
      expect(primera.ventaCup, 1200);
      expect(primera.costoCup, 720);
      expect(primera.gananciaCup, 480);
      expect(primera.esMixta, isFalse);
      expect(primera.fecha, isNotNull);
      expect(preview.ordenes.last.idOperacionVenta, 402);
    });

    test('ventas ya liquidadas en el periodo', () {
      final preview = previewDe(respuestaYaLiquidadas);

      expect(preview.puedeLiquidar, isFalse);
      expect(preview.motivoNoLiquidable, 'YA_LIQUIDADAS');
      expect(preview.tieneYaLiquidadas, isTrue);
      expect(preview.ordenesYaLiquidadas, hasLength(2));
      expect(preview.ordenesYaLiquidadas.first.idOperacionVenta, 401);
      expect(preview.ordenesYaLiquidadas.first.idLiquidacion, 77);
    });

    test('venta mixta: el tanque no se puede liquidar solo', () {
      final preview = previewDe(respuestaVentaMixta);

      expect(preview.puedeLiquidar, isFalse);
      expect(preview.motivoNoLiquidable, 'VENTA_MIXTA');
      expect(preview.ventasMixtas, [401]);
      expect(preview.tieneVentasMixtas, isTrue);
      expect(preview.ordenes.single.esMixta, isTrue);
    });

    test('fromJson defensivo: claves ausentes y textos numéricos', () {
      final preview = CombustibleLiquidacionPreview.fromJson({});
      expect(preview.idTienda, isNull);
      expect(preview.modo, 'creacion');
      expect(preview.ordenes, isEmpty);
      expect(preview.ordenesYaLiquidadas, isEmpty);
      expect(preview.ventasMixtas, isEmpty);
      expect(preview.ganancia, 0);
      expect(preview.puedeLiquidar, isFalse);
      expect(preview.motivoNoLiquidable, isNull);
      expect(preview.tieneVentasMixtas, isFalse);
      expect(preview.capital, isEmpty);
      expect(preview.tieneCapital, isFalse);

      final conTextos = CombustibleLiquidacionPreview.fromJson({
        'cantidad_ordenes': '3',
        'venta_total': '1800.50',
        'ganancia': '-20.25',
        'motivo_no_liquidable': '',
        'puede_liquidar': true,
      });
      expect(conTextos.cantidadOrdenes, 3);
      expect(conTextos.ventaTotal, 1800.5);
      expect(conTextos.ganancia, -20.25);
      expect(conTextos.motivoNoLiquidable, isNull);
      expect(conTextos.puedeLiquidar, isTrue);

      final conCapital = CombustibleLiquidacionPreview.fromJson({
        'puede_liquidar': true,
        'capital_a_devolver': [
          {
            'id_inversor': 7,
            'nombre': 'Ana',
            'moneda': 'CUP',
            'monto': 120000,
            'cantidad': 400,
            'pendiente': 300000,
            'id_aporte': 3,
            'id_compra_linea': 9,
            'tipo_origen': 'venta',
          },
          {
            'id_inversor': 7,
            'nombre': 'Ana',
            'moneda': 'USD',
            'monto': 500,
            'cantidad': 400,
            'pendiente': 500,
            'via': 'recepcion',
            'tipo_origen': 'costo_recepcion',
            'id_recepcion_costo_fuente': 11,
          },
        ],
        'capital_merma_a_devolver': [
          {
            'id_inversor': 8,
            'nombre': 'Luis',
            'moneda': 'CUP',
            'monto': 2000,
            'cantidad': 10,
            'tipo_origen': 'merma',
          },
        ],
        'capital_merma': 2000,
        'ganancia': 10000,
        'ganancia_neta': 8000,
      });
      expect(conCapital.tieneCapital, isTrue);
      expect(conCapital.tieneCapitalCompra, isTrue);
      expect(conCapital.tieneCapitalRecepcion, isTrue);
      // Merma se puede parsear de payloads viejos, pero no baja la ganancia:
      // la liquidación solo maneja ventas.
      expect(conCapital.capitalMermaTotal, 2000);
      expect(conCapital.ganancia, 10000);
      expect(conCapital.gananciaNeta, 10000);
      expect(conCapital.capitalCompra.single.monto, 120000);
      expect(conCapital.capitalRecepcion.single.monto, 500);
      expect(conCapital.capitalRecepcion.single.esCostoRecepcion, isTrue);
    });
  });

  group('resultado de fn_fdi_crear_liquidacion_combustible', () {
    test('liquidación nueva', () {
      final resultado = CombustibleLiquidacionResultado.fromJson({
        'status': 'ok',
        'duplicada': false,
        'id_liquidacion': 88,
        'id_tienda': 4,
        'id_producto': 9,
        'producto': 'GASOLINA',
        'isotanque': 'T-01',
        'cantidad_ordenes': 2,
        'venta_total': 1800,
        'costo_total': 1080,
        'ganancia_reporte': 720,
        'ganancia_retirada': 0,
        'diferencia': 0,
        'ventas_congeladas': 2,
      });
      expect(resultado.ok, isTrue);
      expect(resultado.duplicada, isFalse);
      expect(resultado.idLiquidacion, 88);
      expect(resultado.cantidadOrdenes, 2);
      expect(resultado.ventaTotal, 1800);
      expect(resultado.ganancia, 720);
      expect(resultado.ventasCongeladas, 2);
      expect(resultado.requiereConfirmacion, isFalse);
    });

    test('replay idempotente: duplicada con la liquidación original', () {
      final resultado = CombustibleLiquidacionResultado.fromJson({
        'status': 'ok',
        'duplicada': true,
        'id_liquidacion': 88,
        'id_tienda': 4,
        'id_producto': 9,
        'isotanque': 'T-01',
        'mensaje': 'Liquidación ya registrada con esa clave: no se duplicó nada',
      });
      expect(resultado.ok, isTrue);
      expect(resultado.duplicada, isTrue);
      expect(resultado.idLiquidacion, 88);
      expect(resultado.cantidadOrdenes, 0);
    });
  });

  group('motivo_no_liquidable traducido', () {
    test('YA_LIQUIDADAS dice cuántas ventas se liquidaron', () {
      final mensaje = mensajeMotivoNoLiquidable(
        motivo: 'YA_LIQUIDADAS',
        yaLiquidadas: 3,
      );
      expect(
        mensaje,
        'Ya se liquidaron 3 ventas de este isotanque en el periodo.',
      );
      expect(
        mensajeMotivoNoLiquidable(motivo: 'YA_LIQUIDADAS', yaLiquidadas: 1),
        contains('1 venta de este isotanque'),
      );
      // Sin conteo (no debería pasar) no inventa una cifra.
      expect(
        mensajeMotivoNoLiquidable(motivo: 'YA_LIQUIDADAS'),
        'Las ventas de este isotanque en el periodo ya se liquidaron.',
      );
    });

    test('NO_HAY_ORDENES dice que no hay ventas en el periodo', () {
      expect(
        mensajeMotivoNoLiquidable(motivo: 'NO_HAY_ORDENES'),
        'No hay ventas de este isotanque por liquidar en el periodo.',
      );
    });

    test('VENTA_MIXTA explica que se liquida en la general', () {
      final mensaje = mensajeMotivoNoLiquidable(
        motivo: 'VENTA_MIXTA',
        ventasMixtas: 2,
      );
      expect(mensaje, contains('2 ventas de este isotanque'));
      expect(mensaje, contains('liquidación general'));
      expect(
        mensajeMotivoNoLiquidable(motivo: 'VENTA_MIXTA', ventasMixtas: 1),
        contains('1 venta de este isotanque'),
      );
    });

    test('motivo desconocido o nulo no filtra códigos', () {
      for (final motivo in [null, '', 'OTRO_MOTIVO']) {
        final mensaje = mensajeMotivoNoLiquidable(motivo: motivo);
        expect(mensaje, 'No se puede liquidar este isotanque en el periodo.');
        expect(mensaje, isNot(contains('_')));
      }
    });
  });

  group('errores del servidor traducidos', () {
    String postgrest(String mensaje, {String code = 'P0002'}) =>
        'PostgrestException(message: $mensaje, code: $code, details: null, '
        'hint: null)';

    test('NO_HAY_ORDENES no llega crudo al usuario', () {
      final mensaje = mensajeErrorCombustible(
        postgrest(
          'NO_HAY_ORDENES: el isotanque T-01 no tiene ventas de GASOLINA '
          'asignadas sin liquidar en el periodo',
        ),
      );
      expect(mensaje, contains('no tiene ventas por liquidar en el periodo'));
      expect(mensaje, contains('ya se liquidó'));
      expect(mensaje, isNot(contains('NO_HAY_ORDENES')));
    });

    test('VENTA_MIXTA', () {
      final mensaje = mensajeErrorCombustible(
        postgrest(
          'VENTA_MIXTA: 1 orden(es) del isotanque T-01 llevan otros productos',
          code: 'P0001',
        ),
      );
      expect(mensaje, contains('otros productos'));
      expect(mensaje, contains('liquidación general'));
      expect(mensaje, isNot(contains('VENTA_MIXTA')));
    });

    test('SOLO_DUENO propone liquidar todo al fondo', () {
      final mensaje = mensajeErrorCombustible(
        postgrest(
          'SOLO_DUENO: solo el dueño puede retirar ganancia de una liquidación',
          code: '42501',
        ),
      );
      expect(mensaje, contains('Solo el dueño'));
      expect(mensaje, contains('fondo'));
      expect(mensaje, isNot(contains('SOLO_DUENO')));
    });

    test('CUENTA_DESTINO_REQUERIDA', () {
      final mensaje = mensajeErrorCombustible(
        postgrest('CUENTA_DESTINO_REQUERIDA: indique la cuenta destino'),
      );
      expect(mensaje, contains('cuenta del fondo'));
      expect(mensaje, isNot(contains('CUENTA_DESTINO_REQUERIDA')));
    });

    test('PERIODO_INVALIDO y MODO_INVALIDO', () {
      final periodo = mensajeErrorCombustible(
        postgrest('PERIODO_INVALIDO: el periodo debe tener desde y hasta'),
      );
      expect(periodo, contains('periodo elegido no es válido'));
      expect(periodo, isNot(contains('PERIODO_INVALIDO')));

      final modo = mensajeErrorCombustible(
        postgrest('MODO_INVALIDO: el modo debe ser creacion'),
      );
      expect(modo, contains('forma de liquidar no es válida'));
      expect(modo, isNot(contains('MODO_INVALIDO')));
    });

    test('CONGELADO_INCOMPLETO avisa que no se guardó nada', () {
      final mensaje = mensajeErrorCombustible(
        postgrest('CONGELADO_INCOMPLETO: se congelaron 1 de 2 ventas'),
      );
      expect(mensaje, contains('no se guardó nada'));
      expect(mensaje, isNot(contains('CONGELADO_INCOMPLETO')));
    });

    test('IDEMPOTENCY_KEY_REQUERIDA y 42501 sin código conocido', () {
      final clave = mensajeErrorCombustible(
        postgrest('IDEMPOTENCY_KEY_REQUERIDA: la clave es obligatoria'),
      );
      expect(clave, contains('clave de seguridad'));
      expect(clave, isNot(contains('IDEMPOTENCY_KEY_REQUERIDA')));

      // `Solo gerente o superadmin puede liquidar` llega sin código: se responde
      // genérico, nunca el texto crudo del motor.
      final permiso = mensajeErrorCombustible(
        postgrest(
          'Solo gerente o superadmin puede liquidar',
          code: '42501',
        ),
      );
      expect(permiso, contains('No se pudo completar la operación'));
      expect(permiso, isNot(contains('superadmin')));
    });
  });

  group('decisión del botón Liquidar', () {
    EstadoLiquidacionIsotanque estado(String isotanque, String json) =>
        EstadoLiquidacionIsotanque(
          isotanque: isotanque,
          preview: previewDe(json),
        );

    test('sin permisos resueltos queda deshabilitado con motivo', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: false,
        puedeLiquidarRol: true,
        estados: [estado('T-01', respuestaConOrdenes)],
      );
      expect(decision.habilitado, isFalse);
      expect(decision.motivo, contains('permisos'));
    });

    test('rol sin liquidación no habilita el botón', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: false,
        estados: [estado('T-01', respuestaConOrdenes)],
      );
      expect(decision.habilitado, isFalse);
      expect(decision.motivo, contains('gerente, dueño o superadministrador'));
    });

    test('producto sin isotanques: no hay nada que liquidar', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: const [],
      );
      expect(decision.habilitado, isFalse);
      expect(decision.motivo, contains('no tiene operaciones en un isotanque'));
    });

    test('se habilita cuando el preview dice puede_liquidar', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: [estado('T-01', respuestaConOrdenes)],
      );
      expect(decision.habilitado, isTrue);
      expect(decision.isotanques, ['T-01']);
      expect(decision.motivo, isNull);
    });

    test('con dos tanques ofrece solo el que tiene ventas pendientes', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: [
          estado('T-01', respuestaYaLiquidadas),
          estado('T-02', respuestaConOrdenes),
        ],
      );
      expect(decision.habilitado, isTrue);
      expect(decision.isotanques, ['T-02']);
    });

    test('ya liquidadas: deshabilitado con el conteo traducido', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: [estado('T-01', respuestaYaLiquidadas)],
      );
      expect(decision.habilitado, isFalse);
      expect(decision.motivo, contains('Ya se liquidaron 2 ventas'));
    });

    test('dos tanques bloqueados: el motivo nombra cada uno', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: [
          estado('T-01', respuestaYaLiquidadas),
          estado('T-02', respuestaRealSinVentas),
        ],
      );
      expect(decision.habilitado, isFalse);
      expect(decision.motivo, contains('T-01:'));
      expect(decision.motivo, contains('T-02:'));
      expect(decision.motivo, contains('No hay ventas de este isotanque'));
    });

    test('mientras carga el preview no es un botón mudo', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: const [EstadoLiquidacionIsotanque(isotanque: 'T-01')],
        comprobando: true,
      );
      expect(decision.habilitado, isFalse);
      expect(decision.motivo, contains('Comprobando si hay ventas'));
    });

    test('preview con error: se habilita para que el diálogo explique', () {
      final decision = decidirLiquidacionCombustible(
        permisosListos: true,
        puedeLiquidarRol: true,
        estados: const [
          EstadoLiquidacionIsotanque(
            isotanque: 'T-01',
            error: 'No se pudo comprobar',
          ),
        ],
      );
      expect(decision.habilitado, isTrue);
    });
  });

  group('pagos y payload p_detalle', () {
    test('agrupa por medio y moneda como el RPC', () {
      final pagos = agruparPagosLiquidacionCombustible(
        [
          {
            'id_medio_pago': 1,
            'moneda': 'CUP',
            'monto': 700,
            'monto_cup_equivalente': 700,
          },
          {
            'id_medio_pago': 1,
            'moneda': 'CUP',
            'monto': 100,
            'monto_cup_equivalente': 100,
          },
          {
            'id_medio_pago': 2,
            'moneda': 'USD',
            'monto': 10,
            'monto_cup_equivalente': 280,
          },
          // Moneda vacía = CUP, igual que `COALESCE(NULLIF(TRIM(moneda),''),'CUP')`.
          {'id_medio_pago': 3, 'moneda': '', 'monto': 50},
        ],
        medios: {1: 'Efectivo', 2: 'Transferencia'},
      );

      expect(pagos, hasLength(3));
      expect(pagos[0].idMedioPago, 1);
      expect(pagos[0].moneda, 'CUP');
      expect(pagos[0].monto, 800);
      expect(pagos[0].montoCup, 800);
      expect(pagos[0].medio, 'Efectivo');
      expect(pagos[0].etiqueta, 'Efectivo (CUP)');
      expect(pagos[1].moneda, 'USD');
      expect(pagos[1].monto, 10);
      expect(pagos[2].moneda, 'CUP');
      expect(pagos[2].montoCup, 50);
    });

    test('todo al fondo: retirada 0 y el vendido como inversión', () {
      final detalle = construirDetalleLiquidacionCombustible(
        reparto: RepartoLiquidacionCombustible.todoAlFondo,
        pagos: [
          const CombustiblePagoMedio(
            idMedioPago: 1,
            moneda: 'CUP',
            monto: 1200,
            montoCup: 1200,
          ),
          const CombustiblePagoMedio(
            idMedioPago: 2,
            moneda: 'USD',
            monto: 22.5,
            montoCup: 600,
          ),
        ],
        gananciaCup: 720,
        ventaCup: 1800,
      );

      expect(detalle, hasLength(2));
      expect(detalle[0]['id_medio_pago'], 1);
      expect(detalle[0]['moneda'], 'CUP');
      expect(detalle[0]['monto_ganancia_retirada'], 0);
      expect(detalle[0]['monto_inversion'], 1200);
      expect(detalle[0]['depositar_inversion'], isTrue);
      expect(detalle[1]['monto_ganancia_retirada'], 0);
      expect(detalle[1]['monto_inversion'], 22.5);
    });

    test('retirar ganancia en CUP: retira la ganancia y deposita el costo', () {
      final detalle = construirDetalleLiquidacionCombustible(
        reparto: RepartoLiquidacionCombustible.retirarGanancia,
        pagos: const [
          CombustiblePagoMedio(
            idMedioPago: 1,
            moneda: 'CUP',
            monto: 1800,
            montoCup: 1800,
          ),
        ],
        gananciaCup: 720,
        ventaCup: 1800,
      );

      expect(detalle.single['monto_ganancia_retirada'], 720);
      expect(detalle.single['monto_inversion'], 1080);
      expect(detalle.single['depositar_inversion'], isTrue);
    });

    test('retirar ganancia multimoneda: reparte por venta y usa la tasa', () {
      final detalle = construirDetalleLiquidacionCombustible(
        reparto: RepartoLiquidacionCombustible.retirarGanancia,
        pagos: const [
          CombustiblePagoMedio(
            idMedioPago: 1,
            moneda: 'CUP',
            monto: 1000,
            montoCup: 1000,
          ),
          CombustiblePagoMedio(
            idMedioPago: 2,
            moneda: 'USD',
            monto: 10,
            montoCup: 280,
          ),
        ],
        gananciaCup: 400,
        ventaCup: 1280,
      );

      // CUP: 400 × 1000/1280 = 312.50 de ganancia; depósito 687.50.
      expect(detalle[0]['moneda'], 'CUP');
      expect(detalle[0]['monto_ganancia_retirada'], 312.5);
      expect(detalle[0]['monto_inversion'], 687.5);

      // USD: 400 × 280/1280 = 87.50 CUP; a tasa 28 USD/CUP = 3.13 USD.
      expect(detalle[1]['moneda'], 'USD');
      expect(
        (detalle[1]['monto_ganancia_retirada'] as double),
        closeTo(3.13, 0.001),
      );
      expect((detalle[1]['monto_inversion'] as double), closeTo(6.87, 0.001));
    });

    test('sin ganancia o sin pagos: no inventa detalle', () {
      expect(
        construirDetalleLiquidacionCombustible(
          reparto: RepartoLiquidacionCombustible.retirarGanancia,
          pagos: const [],
          gananciaCup: 400,
          ventaCup: 800,
        ),
        isEmpty,
      );

      final detalle = construirDetalleLiquidacionCombustible(
        reparto: RepartoLiquidacionCombustible.retirarGanancia,
        pagos: const [
          CombustiblePagoMedio(
            idMedioPago: 1,
            moneda: 'CUP',
            monto: 500,
            montoCup: 500,
          ),
        ],
        gananciaCup: 0,
        ventaCup: 500,
      );
      expect(detalle.single['monto_ganancia_retirada'], 0);
      expect(detalle.single['monto_inversion'], 500);
    });

    test('ganancia retirada para mostrar antes de confirmar', () {
      final pagos = [
        const CombustiblePagoMedio(
          idMedioPago: 1,
          moneda: 'CUP',
          monto: 1800,
          montoCup: 1800,
        ),
      ];
      expect(
        gananciaRetiradaLiquidacion(
          reparto: RepartoLiquidacionCombustible.todoAlFondo,
          pagos: pagos,
          gananciaCup: 720,
        ),
        0,
      );
      expect(
        gananciaRetiradaLiquidacion(
          reparto: RepartoLiquidacionCombustible.retirarGanancia,
          pagos: pagos,
          gananciaCup: 720,
        ),
        720,
      );
      expect(
        gananciaRetiradaLiquidacion(
          reparto: RepartoLiquidacionCombustible.retirarGanancia,
          pagos: pagos,
          gananciaCup: -50,
        ),
        0,
      );
    });

    test('resumen de salida: capital del tanque y ganancia por %', () {
      final salidas = resumenSalidaInversoresCombustible(
        capital: const [
          CapitalADevolver(
            idInversor: 1,
            nombre: 'Yoelvis',
            moneda: 'CUP',
            monto: 120000,
          ),
          CapitalADevolver(
            idInversor: 2,
            nombre: 'Odeimys',
            moneda: 'CUP',
            monto: 80000,
          ),
        ],
        inversores: const [
          {'id': 1, 'nombre': 'Yoelvis', 'porcentaje': 60},
          {'id': 2, 'nombre': 'Odeimys', 'porcentaje': 40},
        ],
        gananciaRetiradaCup: 1000,
      );
      expect(salidas, hasLength(2));
      expect(salidas[0].nombre, 'Yoelvis');
      expect(salidas[0].capital.single.pct, closeTo(60, 0.001));
      expect(salidas[0].capital.single.monto, 120000);
      expect(salidas[0].gananciaCup, 600);
      expect(salidas[0].gananciaPct, closeTo(60, 0.001));
      expect(salidas[1].capital.single.pct, closeTo(40, 0.001));
      expect(salidas[1].gananciaCup, 400);
      expect(formatearPctSalidaCombustible(60), '60%');
      expect(formatearPctSalidaCombustible(43.9), '43.90%');
    });
  });

  group('mensaje de éxito', () {
    test('liquidación nueva con las cifras del servidor', () {
      final mensaje = mensajeResultadoLiquidacionCombustible(
        CombustibleLiquidacionResultado.fromJson({
          'status': 'ok',
          'duplicada': false,
          'id_liquidacion': 88,
          'cantidad_ordenes': 1,
          'venta_total': 1800,
          'ganancia_reporte': 720,
        }),
      );
      expect(mensaje, contains('Liquidación registrada'));
      expect(mensaje, contains('1 venta'));
      expect(mensaje, contains('1,800.00 CUP'));
      expect(mensaje, contains('720.00 CUP'));
    });

    test('replay dice que ya se había registrado', () {
      final mensaje = mensajeResultadoLiquidacionCombustible(
        CombustibleLiquidacionResultado.fromJson({
          'status': 'ok',
          'duplicada': true,
          'id_liquidacion': 88,
        }),
      );
      expect(mensaje, 'Esa liquidación ya se había registrado: no se duplicó '
          'nada.');
    });
  });
}