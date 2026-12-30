import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ventiq_app/services/auto_sync_service.dart';
import 'package:ventiq_app/services/expense_subcategory_service.dart';

/// Fase 6: clasificación de egresos en el TPV.
/// Las pruebas de texto son contrato del cliente y del SQL; la ejecución real
/// en PostgreSQL se prueba en newa con ROLLBACK.
void main() {
  group('Categorías de gasto del TPV', () {
    test('normaliza la relación de PostgREST', () {
      final s = ExpenseSubcategoryService.normalizar({
        'id': 26,
        'id_categoria_gasto': 12,
        'denominacion': 'Soporte Técnico',
        'naturaleza': 'otros',
        'funcion': 'administracion',
        'relacion_operacion': 'operativo',
        'comportamiento': 'fijo',
        'sale_dinero': true,
        'aviso': 'No descuenta dinero.',
        'id_tienda': null,
        'app_nom_categoria_gasto': {'id': 12, 'denominacion': 'Gastos Tecnológicos'},
      });
      expect(s['id'], 26);
      expect(s['categoria'], 'Gastos Tecnológicos');
      expect(s['denominacion'], 'Soporte Técnico');
      expect(s['sale_dinero'], isTrue);
      expect(ExpenseSubcategoryService.etiqueta(s),
          'Gastos Tecnológicos · Soporte Técnico');
    });

    test('normaliza una fila plana de la caché', () {
      final s = ExpenseSubcategoryService.normalizar({
        'id': 1,
        'denominacion': 'Alquileres',
        'categoria': 'Otros',
        'sale_dinero': true,
      });
      expect(s['id'], 1);
      expect(s['categoria'], 'Otros');
      expect(s['denominacion'], 'Alquileres');
      expect(ExpenseSubcategoryService.etiqueta(s), 'Otros · Alquileres');
      expect(ExpenseSubcategoryService.etiqueta({'denominacion': 'Multas'}),
          'Multas');
    });

    test('el catálogo de sync incluye las categorías de gasto', () {
      expect(SyncModuleCatalog.downloads,
          contains(SyncModule.expenseSubcategories));
      expect(SyncModuleCatalog.all, SyncModule.values.toSet());
      expect(
        SyncModuleCatalog.offlineReadinessRequired,
        isNot(contains(SyncModule.expenseSubcategories)),
        reason: 'sin categorías el egreso puede registrarse sin clasificar',
      );
    });
  });

  group('Contrato Fase 6', () {
    final screen =
        File('lib/screens/egreso_screen.dart').readAsStringSync();
    final sync =
        File('lib/services/auto_sync_service.dart').readAsStringSync();
    final service =
        File('lib/services/expense_subcategory_service.dart').readAsStringSync();
    final prep =
        File('lib/services/device_offline_prep_service.dart').readAsStringSync();
    final sql = File(
      '../ventiq_admin_app/lib/sql/finanzas/07_tpv_clasificacion_egresos.sql',
    ).readAsStringSync();

    test('el TPV pregunta si es gasto y pide la subcategoría', () {
      expect(screen, contains('¿Es un gasto?'));
      expect(screen, contains('No / clasificar después'));
      expect(screen, contains('Sí, es un gasto'));
      expect(screen, contains('Categoría del gasto'));
      expect(screen, contains("'fn_registrar_egreso_offline_v3'"));
      expect(screen, contains("'p_id_subcategoria': idSubcategoria"));
      expect(screen, contains('idSubcategoria: idSubcategoriaEnvio'));
      expect(screen, contains('id_subcategoria_gasto'));
      // Las versiones anteriores del backend siguen recibiendo la v2.
      expect(screen, contains("'fn_registrar_egreso_offline_v2'"));
      // Fondo de Caja = traslado, nunca gasto.
      expect(screen, contains('_contabilizarFondoCaja = false'));
      expect(screen, contains('_esGasto = false'));
    });

    test('la cola offline lleva la clasificación y la sincroniza', () {
      expect(sync, contains('expenseSubcategories'));
      expect(sync, contains("syncedData['expense_subcategories']"));
      expect(sync, contains('_syncExpenseSubcategories'));
      expect(sync, contains("egresoData['id_subcategoria_gasto']"));
      expect(sync, contains("'fn_registrar_egreso_offline_v3'"));
      expect(sync, contains("'p_id_subcategoria': idSubcategoria"));
      expect(sync, contains('fn_registrar_egreso_offline_v2'));
      expect(prep, contains('SyncModule.expenseSubcategories'));
    });

    test('las categorías de gasto se descargan a la caché offline', () {
      expect(service, contains("cacheKey = 'expense_subcategories'"));
      expect(service, contains(".eq('sale_dinero', true)"));
      expect(service, contains("id_tienda.is.null,id_tienda.eq."));
      expect(service, contains('app_nom_categoria_gasto!inner'));
      expect(service, contains('guardarCache'));
    });

    test('el SQL crea el gasto desde el egreso de forma idempotente', () {
      expect(sql, contains('fn_registrar_egreso_offline_v3_m01'));
      expect(sql, contains('_gasto_clasificar_egreso_tpv'));
      expect(sql, contains('pg_advisory_xact_lock'));
      expect(sql, contains('clasificacion_error'));
      expect(sql, contains("'ya_clasificado'"));
      expect(sql, contains('client_uuid = p_client_uuid'));
      expect(sql, contains('subcategoria_gasto_select_tpv'));
      expect(sql, contains('fn_gasto_editar'));
      expect(sql, contains('id_subcategoria_gasto'));
      expect(sql, contains('revoke all on function public._gasto_egresos'));
    });
  });
}
