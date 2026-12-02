-- ============================================================================
-- M01 FASE 3 PASO A — revocacion y search_path en DEFINER legacy.
--  Cierra anon/PUBLIC (y authenticated donde aplica) sobre las entradas
--  privilegiadas; los wrappers fn_m01_* quedan como unica via para clientes.
--  service_role conserva EXECUTE para llamadas servidor. No toca datos ni
--  policies. Riesgo: clientes VIEJOS que llamen las legacy directo fallaran
--  con 42501 (los publicados ya van por _m01).
-- ============================================================================
BEGIN;

SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';
    END IF;
    IF has_schema_privilege('anon', 'public', 'CREATE')
       OR has_schema_privilege('authenticated', 'public', 'CREATE') THEN
        RAISE EXCEPTION 'public permite CREATE a roles no confiables; revisar antes de aplicar';
    END IF;
END;
$preflight$;

-- ============================================================================
-- Fuente: m01_r0d_entradas_protegidas_propuesta.sql
-- ============================================================================

-- =====================================================
-- 1) search_path fijo en DEFINER legacy sin el (o con 'public' debil)
-- =====================================================

ALTER FUNCTION public.crear_tpv_completo(bigint, bigint, character varying, jsonb, jsonb[], jsonb[], uuid) SET search_path = pg_catalog, public;

ALTER FUNCTION public.create_gerente_from_email(text, text, text, bigint) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_asignar_vendedor(uuid, bigint, bigint, bigint) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_desasignar_vendedor(uuid, bigint) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_asignar_supervisor(uuid, bigint, bigint) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_desasignar_supervisor(uuid, bigint) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_asignar_jefe_cocina(uuid, bigint, bigint, boolean) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_insertar_trabajador_basico(bigint, character varying, character varying, uuid, integer) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_restaurar_trabajador(bigint, bigint) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_hr_update_worker_salary(integer, integer, numeric, numeric, uuid, text, text, numeric) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_is_superadmin_full_access() SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_user_is_dueno(bigint) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_check_is_hr_user(uuid, integer) SET search_path = pg_catalog, public;

ALTER FUNCTION public.fn_hr_assert_access(bigint) SET search_path = pg_catalog, public;

-- INVOKER sin path propio: el wrapper deja search_path en pg_catalog y
-- app_dat_tienda deja de resolverse. public va despues de pg_catalog.
ALTER FUNCTION public.crear_estructura_tienda(uuid, character varying, character varying, character varying, character varying, character varying, character varying, character varying, numeric, numeric, jsonb, jsonb, jsonb, jsonb) SET search_path = pg_catalog, public;


-- =====================================================
-- 2) Las DEFINER sensibles dejan de ser invocables por clientes
-- =====================================================

REVOKE EXECUTE ON FUNCTION public.fn_asignar_vendedor(uuid, bigint, bigint, bigint) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_desasignar_vendedor(uuid, bigint) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_asignar_supervisor(uuid, bigint, bigint) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_desasignar_supervisor(uuid, bigint) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_asignar_jefe_cocina(uuid, bigint, bigint, boolean) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.create_gerente_from_email(text, text, text, bigint) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.crear_tpv_completo(bigint, bigint, character varying, jsonb, jsonb[], jsonb[], uuid) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.crear_estructura_tienda(uuid, character varying, character varying, character varying, character varying, character varying, character varying, character varying, numeric, numeric, jsonb, jsonb, jsonb, jsonb) FROM PUBLIC, anon, authenticated;


GRANT EXECUTE ON FUNCTION public.fn_asignar_vendedor(uuid, bigint, bigint, bigint) TO service_role;

GRANT EXECUTE ON FUNCTION public.fn_desasignar_vendedor(uuid, bigint) TO service_role;

GRANT EXECUTE ON FUNCTION public.fn_asignar_supervisor(uuid, bigint, bigint) TO service_role;

GRANT EXECUTE ON FUNCTION public.fn_desasignar_supervisor(uuid, bigint) TO service_role;

GRANT EXECUTE ON FUNCTION public.fn_asignar_jefe_cocina(uuid, bigint, bigint, boolean) TO service_role;

GRANT EXECUTE ON FUNCTION public.create_gerente_from_email(text, text, text, bigint) TO service_role;

GRANT EXECUTE ON FUNCTION public.crear_tpv_completo(bigint, bigint, character varying, jsonb, jsonb[], jsonb[], uuid) TO service_role;

GRANT EXECUTE ON FUNCTION public.crear_estructura_tienda(uuid, character varying, character varying, character varying, character varying, character varying, character varying, character varying, numeric, numeric, jsonb, jsonb, jsonb, jsonb) TO service_role;


-- =====================================================
-- 3) Wrappers validados (actor auth.uid(); delegan en la legacy)
-- =====================================================









REVOKE ALL ON FUNCTION public.fn_m01_asignar_vendedor(uuid, bigint, bigint, bigint) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_m01_desasignar_vendedor(uuid, bigint) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_m01_asignar_supervisor(uuid, bigint, bigint) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_m01_desasignar_supervisor(uuid, bigint) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_m01_asignar_jefe_cocina(uuid, bigint, bigint, boolean) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_m01_crear_tpv(bigint, bigint, character varying, jsonb, jsonb[], jsonb[]) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_m01_crear_gerente(text, text, text, bigint) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_m01_crear_estructura_tienda(character varying, character varying, character varying, character varying, character varying, character varying, character varying, numeric, numeric, jsonb, jsonb, jsonb, jsonb) FROM PUBLIC, anon;


GRANT EXECUTE ON FUNCTION public.fn_m01_asignar_vendedor(uuid, bigint, bigint, bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_desasignar_vendedor(uuid, bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_asignar_supervisor(uuid, bigint, bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_desasignar_supervisor(uuid, bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_asignar_jefe_cocina(uuid, bigint, bigint, boolean) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_crear_tpv(bigint, bigint, character varying, jsonb, jsonb[], jsonb[]) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_crear_gerente(text, text, text, bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_crear_estructura_tienda(character varying, character varying, character varying, character varying, character varying, character varying, character varying, numeric, numeric, jsonb, jsonb, jsonb, jsonb) TO authenticated;

-- ============================================================================
-- Fuente: m01_r0f_invoker_roles_propuesta.sql
-- ============================================================================

-- Edicion basica: nombres/apellidos. Identidad solo por la RPC dedicada.


-- Agregar rol: tienda y uuid derivados del trabajador, nunca del llamador.


-- Actualizar datos de rol: ambito derivado; coherencia de vinculos.


-- Eliminar rol: ambito derivado; dueno no se elimina por esta via.


-- Direct legacy execution blocked for clients.

REVOKE EXECUTE ON FUNCTION public.fn_editar_trabajador_basico(bigint, text, text, uuid) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_agregar_rol_trabajador(bigint, bigint, text, uuid, bigint, bigint, text, bigint, boolean) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_actualizar_datos_rol_trabajador(bigint, text, bigint, bigint, text, bigint, boolean) FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.fn_eliminar_rol_trabajador(bigint, text, bigint) FROM PUBLIC, anon, authenticated;


GRANT EXECUTE ON FUNCTION public.fn_m01_editar_trabajador_basico(bigint, text, text, uuid) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_agregar_rol_trabajador(bigint, bigint, text, uuid, bigint, bigint, text, bigint, boolean) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_actualizar_datos_rol_trabajador(bigint, text, bigint, bigint, text, bigint, boolean) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_eliminar_rol_trabajador(bigint, text, bigint) TO authenticated;

-- ============================================================================
-- Fuente: m01_r0h_vendor_assign_offline_propuesta.sql
-- ============================================================================


REVOKE ALL ON FUNCTION public.fn_admin_caja_vendor_assign_tpv_offline(uuid,bigint,bigint)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.fn_admin_caja_vendor_assign_tpv_offline(uuid,bigint,bigint)
    TO authenticated;

-- ============================================================================
-- Fuente: m01_r0h_vendor_flags_offline_propuesta.sql
-- ============================================================================


REVOKE ALL ON FUNCTION public.fn_admin_caja_vendor_flags_offline(uuid,bigint,boolean)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.fn_admin_caja_vendor_flags_offline(uuid,bigint,boolean)
    TO authenticated;

-- ============================================================================
-- Fuente: m01_r0i_caja_cocina_propuesta.sql
-- ============================================================================












REVOKE ALL ON FUNCTION public.fn_apertura_turno_offline(uuid,numeric,bigint,bigint,uuid,boolean,jsonb,text,timestamptz)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_apertura_turno_offline(uuid,numeric,bigint,bigint,uuid,boolean,jsonb,text,timestamptz)
    TO authenticated;

REVOKE ALL ON FUNCTION public.fn_cerrar_turno_offline(uuid,bigint,numeric,uuid,jsonb,text,timestamptz)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_cerrar_turno_offline(uuid,bigint,numeric,uuid,jsonb,text,timestamptz)
    TO authenticated;

REVOKE ALL ON FUNCTION public.fn_registrar_egreso_offline(uuid,bigint,numeric,character varying,character varying,text,smallint,uuid)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_registrar_egreso_offline(uuid,bigint,numeric,character varying,character varying,text,smallint,uuid)
    TO authenticated;

REVOKE ALL ON FUNCTION public.fn_registrar_egreso_offline_v2(uuid,bigint,numeric,character varying,character varying,text,smallint,uuid,text)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_registrar_egreso_offline_v2(uuid,bigint,numeric,character varying,character varying,text,smallint,uuid,text)
    TO authenticated;

REVOKE ALL ON FUNCTION public.fn_pedir_item_cuenta_offline(uuid,bigint,bigint,numeric,numeric,bigint,bigint,bigint,bigint,numeric,bigint,jsonb,jsonb,text,text,text,uuid,boolean)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_pedir_item_cuenta_offline(uuid,bigint,bigint,numeric,numeric,bigint,bigint,bigint,bigint,numeric,bigint,jsonb,jsonb,text,text,text,uuid,boolean)
    TO authenticated;

REVOKE ALL ON FUNCTION public.fn_cambiar_estado_comanda_item_offline(uuid,bigint,smallint)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_cambiar_estado_comanda_item_offline(uuid,bigint,smallint)
    TO authenticated;

REVOKE ALL ON FUNCTION public.fn_m01_cerrar_turno_residual(uuid,bigint,text)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_m01_cerrar_turno_residual(uuid,bigint,text)
    TO authenticated;

-- ============================================================================
-- Fuente: m01_r0i_venta_offline_v4_propuesta.sql
-- ============================================================================


REVOKE ALL ON FUNCTION public.fn_registrar_venta_offline_v4(uuid,bigint,uuid,jsonb,text,text,text,smallint,bigint,timestamptz,jsonb)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.fn_registrar_venta_offline_v4(uuid,bigint,uuid,jsonb,text,text,text,smallint,bigint,timestamptz,jsonb)
    TO authenticated;


REVOKE ALL ON FUNCTION public.fn_registrar_venta_offline_v3(uuid,bigint,uuid,jsonb,text,text,text,smallint,bigint,timestamptz,jsonb)
    FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.fn_registrar_venta_offline(uuid,bigint,uuid,jsonb,text,text,text,smallint,bigint,timestamptz)
    FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.fn_registrar_venta_offline(uuid,bigint,uuid,jsonb,text,text,text,smallint,bigint,timestamptz,jsonb)
    FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.fn_registrar_venta_offline_v2(uuid,bigint,uuid,jsonb,text,text,text,smallint,bigint,timestamptz,jsonb)
    FROM PUBLIC, anon, authenticated;

-- ============================================================================
-- Fuente: m01_r0i_pago_offline_propuesta.sql
-- ============================================================================


REVOKE ALL ON FUNCTION public.fn_registrar_pago_venta_offline(uuid,bigint,jsonb,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.fn_registrar_pago_venta_offline(uuid,bigint,jsonb,uuid)
    TO authenticated;

-- ============================================================================
-- Fuente: m01_r0i_estado_offline_propuesta.sql
-- ============================================================================


REVOKE ALL ON FUNCTION public.fn_registrar_cambio_estado_offline(uuid,bigint,smallint,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.fn_registrar_cambio_estado_offline(uuid,bigint,smallint,uuid)
    TO authenticated;

-- ============================================================================
-- Fuente: m01_r0g_offline_definer_propuesta.sql
-- ============================================================================

-- Fija search_path y acota EXECUTE en toda la flota.

DO $hardening$
DECLARE
    f record;
    v_sig text;
BEGIN
    FOR f IN
        SELECT p.oid, p.proname,
               pg_get_function_identity_arguments(p.oid) AS args
        FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.prosecdef
          AND (p.proname LIKE 'fn\_%\_offline%' ESCAPE '\'
               OR p.proname LIKE 'fn_registrar_%'
               OR p.proname LIKE 'fn_admin_caja_%')
          AND p.proname NOT LIKE 'fn_m01_%'
    LOOP
        v_sig := format('public.%I(%s)', f.proname, f.args);
        EXECUTE format('ALTER FUNCTION %s SET search_path = pg_catalog, public', v_sig);
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', v_sig);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', v_sig);
    END LOOP;
END;
$hardening$;


-- Verificacion: estas funciones legacy NO deben ser ejecutables por anon.
SELECT p.proname,
       has_function_privilege('anon', p.oid, 'EXECUTE')        AS anon_exec,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_exec
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname='public' AND p.proname IN (
  'fn_asignar_vendedor','fn_desasignar_vendedor','fn_asignar_supervisor',
  'fn_desasignar_supervisor','fn_asignar_jefe_cocina','create_gerente_from_email',
  'crear_tpv_completo','crear_estructura_tienda','fn_editar_trabajador_basico',
  'fn_agregar_rol_trabajador','fn_actualizar_datos_rol_trabajador',
  'fn_eliminar_rol_trabajador','fn_registrar_venta_offline_v3',
  'fn_registrar_venta_offline_v2','fn_registrar_venta_offline',
  'fn_registrar_pago_venta_offline','fn_registrar_cambio_estado_offline')
ORDER BY 1;

COMMIT;
