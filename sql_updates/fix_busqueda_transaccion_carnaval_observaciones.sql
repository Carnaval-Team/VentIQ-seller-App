-- ============================================================================
-- Fix: timeout 57014 / 500 en la búsqueda del número de transacción (Carnaval)
-- ============================================================================
-- Síntoma en producción (2026-12-03 18:49–18:53):
--   GET /rest/v1/app_dat_operaciones?select=id,observaciones
--       &observaciones=ilike.%25Número de transacción%25
--       &observaciones=ilike.%25MM605GT9Z7987%25      -> 500
--   postgres: canceling statement due to statement timeout (57014), 8.03 s
--
-- Causa:
--   1) `observaciones` es varchar sin índice de trigramas: ILIKE '%…%' obliga a
--      un seq scan de las 188 283 filas (24 MB de heap, 72 MB con índices).
--   2) La policy m01_operaciones_leer aplica `fn_config_tienda_puede_leer(id_tienda)`
--      como qual por fila. Como el argumento varía en cada fila, se evalúa 188k
--      veces y cada evaluación encadena hasta 10 EXISTS. Ese es el multiplicador
--      que empuja la consulta de 160 ms (medido sin RLS) a >8 s.
--   3) El cliente (ventiq_admin_app/lib/services/carnaval_service.dart:2579) no
--      filtra por id_tienda ni acota con limit(), así que siempre recorre todo.
--
-- El rol `authenticated` tiene statement_timeout = 8s (rolconfig), de ahí que
-- el request muera exactamente 8 s después de entrar.
--
-- Este script es ADITIVO: solo crea un índice. No toca datos ni policies.
-- ============================================================================

-- Preflight: pg_trgm debe estar instalada (en producción ya lo está, 1.6).
DO $preflight$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_trgm') THEN
    RAISE EXCEPTION 'Falta la extensión pg_trgm; ejecutar CREATE EXTENSION pg_trgm;';
  END IF;
  IF to_regclass('public.app_dat_operaciones') IS NULL THEN
    RAISE EXCEPTION 'Falta public.app_dat_operaciones';
  END IF;
END;
$preflight$;

-- Índice GIN de trigramas para ILIKE '%…%' sobre observaciones.
-- CONCURRENTLY evita bloquear escrituras del TPV; NO puede ejecutarse dentro de
-- una transacción. Ejecutar en el SQL Editor (autocommit) o fuera de un bloque
-- BEGIN/COMMIT. Si se usa un runner que envuelve en transacción, aplicar este
-- script con la sentencia sin CONCURRENTLY (bloquea escrituras ~1-2 s).
CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_operaciones_obs_trgm
    ON public.app_dat_operaciones
    USING gin (observaciones gin_trgm_ops);

-- ============================================================================
-- Verificación (solo lectura) después de aplicar
-- ============================================================================

-- 1) El índice existe y es válido (indisvalid debe ser true).
SELECT c.relname AS index_name, i.indisvalid, i.indisready
FROM pg_class c
JOIN pg_index i ON i.indexrelid = c.oid
WHERE c.relname = 'idx_operaciones_obs_trgm';

-- 2) El plan debe dejar de ser Seq Scan sobre 188k filas y pasar a Bitmap Index
--    Scan. Comparar con el plan anterior:
--      Parallel Seq Scan ... Rows Removed by Filter: 94148 ... 160 ms
EXPLAIN (ANALYZE, COSTS ON, BUFFERS OFF, TIMING ON)
SELECT id, observaciones
FROM public.app_dat_operaciones
WHERE observaciones ILIKE '%Número de transacción%'
  AND observaciones ILIKE '%MM605GT9Z7987%';

-- 3) Equivalentes ya indexados (no se tocan, se documentan para no duplicar):
--    idx_operaciones_obs_venta_carnaval  -> btree parcial para 'Venta desde orden %'
-- ============================================================================
