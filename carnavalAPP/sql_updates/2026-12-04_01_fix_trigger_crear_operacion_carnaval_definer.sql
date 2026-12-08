-- ============================================================================
-- Fix: la operación de Inventtia no se crea desde el checkout de Carnaval
-- ============================================================================
-- Síntoma
--   Órdenes creadas en carnavalapp."Orders" (6486, 6488..6495) sin operación
--   tipo 2 en public.app_dat_operaciones. La 6487 sí la generó (196896).
--   Sin errores en los logs de Postgres.
--
-- Causa
--   carnavalapp.fn_crear_operacion_desde_orden2() es SECURITY INVOKER, así que
--   el trigger trg_crear_operacion_orden se ejecuta con el JWT del comprador
--   (rol authenticated). Dentro hace:
--
--       SELECT id INTO v_tienda_id
--         FROM public.app_dat_tienda
--        WHERE id_tienda_carnaval = NEW.proveedor;   -- 38
--       IF v_tienda_id IS NULL THEN CONTINUE; END IF;
--
--   public.app_dat_tienda tiene RLS con la policy m01_tienda_leer:
--       USING (fn_config_tienda_puede_leer(id))
--   Un comprador de Carnaval no es dueño/gerente/vendedor/etc. de esa tienda,
--   así que la SELECT devuelve 0 filas, v_tienda_id queda NULL y el trigger
--   sale por CONTINUE, en silencio, sin crear nada.
--
--   Ese filtro empezó a morder el 2026-12-02 14:45 (-05), cuando se aplicó
--   "M01 FASE 3 PASO B — RLS/policies de membresia ... acceso acotado por
--   tienda". Hasta 6485 (2 dic 10:55) las policies eran permisivas.
--   La 6487 del 3 dic funcionó porque su comprador era el usuario 1
--   (superadmin nivel 1 + gerente), el único que pasa el filtro.
--
-- Arreglo
--   La función debe correr con los privilegios de su owner (postgres,
--   rolbypassrls = true), igual que sus hermanas fn_orderdetails_ajustar_erp y
--   fn_orderdetails_topar_cantidad, que ya son SECURITY DEFINER.
--
--   NO se relajan policies: el acotado por tienda es correcto. El error es que
--   un trigger que escribe en el ERP corría con permisos del cliente.
--
-- Requisitos
--   Ejecutar como postgres en el SQL Editor (autocommit). Idempotente.
-- ============================================================================

BEGIN;

SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '60s';

-- ----------------------------------------------------------------------------
-- Preflight
-- ----------------------------------------------------------------------------
DO $preflight$
DECLARE
    v_owner_bypass boolean;
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';
    END IF;

    IF to_regprocedure('carnavalapp.fn_crear_operacion_desde_orden2()') IS NULL THEN
        RAISE EXCEPTION 'Falta carnavalapp.fn_crear_operacion_desde_orden2()';
    END IF;

    SELECT r.rolbypassrls
      INTO v_owner_bypass
      FROM pg_proc p
      JOIN pg_roles r ON r.oid = p.proowner
     WHERE p.oid = 'carnavalapp.fn_crear_operacion_desde_orden2()'::regprocedure;

    IF NOT COALESCE(v_owner_bypass, false) THEN
        RAISE EXCEPTION
            'El owner de la funcion no tiene BYPASSRLS: SECURITY DEFINER no resolveria el filtro por tienda';
    END IF;
END;
$preflight$;

-- ----------------------------------------------------------------------------
-- Fix
-- ----------------------------------------------------------------------------
ALTER FUNCTION carnavalapp.fn_crear_operacion_desde_orden2() SECURITY DEFINER;

-- Obligatorio en DEFINER: sin search_path fijo la función es un vector de
-- escalada (un objeto en pg_temp podría resolver antes que public.*).
ALTER FUNCTION carnavalapp.fn_crear_operacion_desde_orden2()
    SET search_path = public, carnavalapp, pg_temp;

-- Es una función trigger, no una RPC. Revocar EXECUTE evita exponerla si el
-- schema se publica por PostgREST.
REVOKE ALL ON FUNCTION carnavalapp.fn_crear_operacion_desde_orden2()
    FROM PUBLIC, anon, authenticated;

-- ----------------------------------------------------------------------------
-- Verificación
-- ----------------------------------------------------------------------------
DO $verify$
DECLARE
    v_definer boolean;
    v_config  text[];
BEGIN
    SELECT p.prosecdef, p.proconfig
      INTO v_definer, v_config
      FROM pg_proc p
     WHERE p.oid = 'carnavalapp.fn_crear_operacion_desde_orden2()'::regprocedure;

    IF NOT v_definer THEN
        RAISE EXCEPTION 'La funcion sigue siendo SECURITY INVOKER';
    END IF;

    IF v_config IS NULL
       OR NOT EXISTS (SELECT 1 FROM unnest(v_config) c WHERE c LIKE 'search_path=%') THEN
        RAISE EXCEPTION 'Falta search_path fijo en la funcion';
    END IF;

    RAISE NOTICE 'OK: fn_crear_operacion_desde_orden2 = SECURITY DEFINER + search_path fijo';
END;
$verify$;

COMMIT;

-- ============================================================================
-- Rollback
-- ============================================================================
-- ALTER FUNCTION carnavalapp.fn_crear_operacion_desde_orden2() SECURITY INVOKER;
-- ALTER FUNCTION carnavalapp.fn_crear_operacion_desde_orden2() RESET search_path;