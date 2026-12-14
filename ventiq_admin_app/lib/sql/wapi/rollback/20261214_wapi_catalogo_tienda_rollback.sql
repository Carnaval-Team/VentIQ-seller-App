-- ============================================================================
--  Rollback de la fase 1 · catálogo de la difusión por almacén/ubicación
--  Fecha: 2026-12-14
--  Plan: docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md
--
--  Qué revierte: SOLO la RPC `fn_wapi_catalogo_tienda`.
--
--  Qué NO revierte (a propósito): las columnas `id_almacen` / `id_ubicacion` de
--  `app_wapi_programacion` y `app_wapi_envio_log`. Son aditivas y nullable: el
--  cliente tolera que falten y, si existen, solo llevan un alcance que la app
--  ignora mientras la RPC no esté. Soltarlas perdería el alcance guardado de las
--  programaciones existentes sin ganar nada.
--
--  Idempotente: `if exists`.
-- ============================================================================

DROP FUNCTION IF EXISTS public.fn_wapi_catalogo_tienda(
    bigint, bigint, bigint, bigint[], text, bigint, boolean, boolean, integer, integer);

-- ----------------------------------------------------------------------------
-- Verificación manual (NO se ejecuta automáticamente):
--
--   SELECT count(*) AS rpc_restante
--     FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
--    WHERE n.nspname = 'public' AND p.proname = 'fn_wapi_catalogo_tienda';
--   -- esperado: 0
-- ----------------------------------------------------------------------------
