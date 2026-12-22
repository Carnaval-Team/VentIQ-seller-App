import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final sql = File(
    '../sql_updates/dep_crear_extraccion_atomica.sql',
  ).readAsStringSync();
  final service = File(
    'lib/services/depositos_bancarios_service.dart',
  ).readAsStringSync();
  final alta = service.substring(
    service.indexOf('Future<DepositoBancario> crearDeposito('),
    service.indexOf('Future<void> cambiarEstadoDeposito('),
  );
  final screen = File(
    'lib/screens/depositos_bancarios/depositos_bancarios_screen.dart',
  ).readAsStringSync();

  test('RPC conserva RLS y valida acceso', () {
    expect(sql, contains('SECURITY INVOKER'));
    expect(sql, contains('fn_user_can_access_tienda'));
    expect(sql, contains('FROM public.app_dat_gerente'));
    expect(sql, contains('FROM public.app_dat_dueno'));
    expect(sql, contains('FROM public.app_dat_superadmin'));
    expect(sql, contains('FROM PUBLIC, anon'));
  });
  test('alta bloquea saldo y registra ambos historiales en la RPC', () {
    expect(sql, contains('id_banco = p_id_banco FOR UPDATE'));
    expect(sql, contains('INSERT INTO public.dep_hist_saldo'));
    expect(sql, contains('INSERT INTO public.dep_hist_estado_deposito'));
    expect(sql, contains('v_saldo - p_valor'));
    expect(sql, isNot(contains('EXCEPTION WHEN')));
  });
  test('reintento verifica identidad y cuerpo antes del debito', () {
    expect(
      sql,
      contains('CREATE UNIQUE INDEX IF NOT EXISTS dep_deposito_solicitud_uq'),
    );
    expect(sql, contains('pg_advisory_xact_lock'));
    expect(sql, contains('v_deposito.valor IS DISTINCT FROM p_valor'));
    expect(
      sql.indexOf('RETURN to_jsonb(v_deposito)'),
      lessThan(sql.indexOf('UPDATE public.dep_dat_saldo')),
    );
    expect(sql, contains('Ya existe una extraccion con ese numero'));
  });
  test('cliente usa RPC sin escritura financiera alternativa', () {
    expect(alta, contains("'dep_crear_extraccion_atomica'"));
    expect(alta, isNot(contains('_upsertSaldo(')));
    expect(alta, isNot(contains('.insert(')));
    expect(alta, contains('paginas.contains(i + 1)'));
    expect(screen, contains('solicitudId: solicitudId'));
    expect(
      screen.indexOf('final solicitudId ='),
      lessThan(screen.indexOf("title: const Text('Nueva extracción')")),
    );
  });
}
