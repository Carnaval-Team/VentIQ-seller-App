-- ============================================================================
-- Mismo defecto en otras dos funciones trigger (corrección preventiva)
-- ============================================================================
-- El 2026-12-04 se corrigió fn_crear_operacion_desde_orden2 pasándola a
-- SECURITY DEFINER (archivo 01). Al auditar el resto del flujo aparecieron dos
-- funciones INVOKER que tocan public.app_dat_operaciones, cuyas policies están
-- acotadas por tienda desde el 2026-12-02:
--
--   1) carnavalapp.fn_crear_operacion_desde_orden()   -> trigger legacy (v1),
--      sin trigger enganchado hoy. Se alinea para que no reintroduzca el bug
--      si alguien la vuelve a enganchar.
--
--   2) carnavalapp.fn_actualizar_estado_operacion()   -> trigger
--      trg_actualizar_estado_orden (AFTER UPDATE OF status ON Orders).
--      Hace SELECT sobre public.app_dat_operaciones, que tiene RLS
--      m01_operaciones_leer (id_tienda = ANY(fn_config_tiendas_legibles())).
--      Para un comprador sin rol devuelve 0 filas, v_encontrado = FALSE y sale
--      por NOTICE. Consecuencia actual: si un cliente cancela o completa su
--      orden desde la app, el estado NO se propaga al ERP. Falla en silencio.
--
-- Este script es OPCIONAL respecto al bug del checkout, pero deja el mismo
-- patrón corregido en toda la familia. Idempotente.
-- ============================================================================

BEGIN;

SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';
    END IF;
END;
$preflight$;

-- ----------------------------------------------------------------------------
-- 1) Trigger legacy fn_crear_operacion_desde_orden
-- ----------------------------------------------------------------------------
DO $blk1$
BEGIN
    IF to_regprocedure('carnavalapp.fn_crear_operacion_desde_orden()') IS NOT NULL THEN
        EXECUTE 'ALTER FUNCTION carnavalapp.fn_crear_operacion_desde_orden() SECURITY DEFINER';
        EXECUTE 'ALTER FUNCTION carnavalapp.fn_crear_operacion_desde_orden() '
             || 'SET search_path = public, carnavalapp, pg_temp';
        EXECUTE 'REVOKE ALL ON FUNCTION carnavalapp.fn_crear_operacion_desde_orden() '
             || 'FROM PUBLIC, anon, authenticated';
        RAISE NOTICE 'OK: fn_crear_operacion_desde_orden -> SECURITY DEFINER';
    ELSE
        RAISE NOTICE 'SKIP: fn_crear_operacion_desde_orden no existe';
    END IF;
END;
$blk1$;

-- ----------------------------------------------------------------------------
-- 2) Propagación de estado de la orden al ERP
-- ----------------------------------------------------------------------------
ALTER FUNCTION carnavalapp.fn_actualizar_estado_operacion() SECURITY DEFINER;
ALTER FUNCTION carnavalapp.fn_actualizar_estado_operacion()
    SET search_path = public, carnavalapp, pg_temp;
REVOKE ALL ON FUNCTION carnavalapp.fn_actualizar_estado_operacion()
    FROM PUBLIC, anon, authenticated;

-- ----------------------------------------------------------------------------
-- Verificación
-- ----------------------------------------------------------------------------
DO $verify$
DECLARE
    r record;
BEGIN
    FOR r IN
        SELECT p.proname, p.prosecdef, p.proconfig
          FROM pg_proc p
          JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'carnavalapp'
           AND p.proname IN ('fn_crear_operacion_desde_orden',
                             'fn_actualizar_estado_operacion')
    LOOP
        IF NOT r.prosecdef THEN
            RAISE EXCEPTION '% sigue siendo SECURITY INVOKER', r.proname;
        END IF;
        IF r.proconfig IS NULL
           OR NOT EXISTS (SELECT 1 FROM unnest(r.proconfig) c WHERE c LIKE 'search_path=%') THEN
            RAISE EXCEPTION '% sin search_path fijo', r.proname;
        END IF;
        RAISE NOTICE 'OK: % = SECURITY DEFINER', r.proname;
    END LOOP;
END;
$verify$;

COMMIT;

-- ============================================================================
-- Rollback
-- ============================================================================
-- ALTER FUNCTION carnavalapp.fn_actualizar_estado_operacion() SECURITY INVOKER;
-- ALTER FUNCTION carnavalapp.fn_actualizar_estado_operacion() RESET search_path;
-- ALTER FUNCTION carnavalapp.fn_crear_operacion_desde_orden() SECURITY INVOKER;
-- ALTER FUNCTION carnavalapp.fn_crear_operacion_desde_orden() RESET search_path;