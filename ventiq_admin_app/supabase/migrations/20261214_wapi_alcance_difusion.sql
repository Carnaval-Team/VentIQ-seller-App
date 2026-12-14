-- ============================================================================
--  WAPI — alcance (almacén / ubicación) de la difusión
--  Fecha: 2026-12-14
--  Plan: docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md (fase 1)
--
--  POR QUÉ
--  -------
--  El alcance elegido en el selector (toda la tienda / almacén / ubicación) se
--  guarda con la programación y en cada fila de `app_wapi_envio_log`, para que
--  una reanudación use el mismo alcance aunque la app se haya reiniciado (D5).
--  Sin `id_almacen`/`id_ubicacion` en el log, reanudar caería a tienda completa.
--
--  ADITIVA E IDEMPOTENTE: columnas nullable con FK, sin DEFAULT. No toca datos.
--
--  ÍNDICES: no se crean. Las columnas solo viajan como payload (no hay ningún
--  filtro por ellas: la programación se lee por `id`/`id_tienda` y los logs por
--  `id_programacion`/`id_tienda`/`id_sesion`). Un índice aquí solo costaría
--  escrituras.
-- ============================================================================

ALTER TABLE public.app_wapi_programacion
  ADD COLUMN IF NOT EXISTS id_almacen   bigint REFERENCES public.app_dat_almacen(id),
  ADD COLUMN IF NOT EXISTS id_ubicacion bigint REFERENCES public.app_dat_layout_almacen(id);

ALTER TABLE public.app_wapi_envio_log
  ADD COLUMN IF NOT EXISTS id_almacen   bigint REFERENCES public.app_dat_almacen(id),
  ADD COLUMN IF NOT EXISTS id_ubicacion bigint REFERENCES public.app_dat_layout_almacen(id);

COMMENT ON COLUMN public.app_wapi_programacion.id_almacen IS
  'Alcance de la difusión: almacén elegido en el selector. NULL = toda la tienda.';
COMMENT ON COLUMN public.app_wapi_programacion.id_ubicacion IS
  'Alcance de la difusión: ubicación dentro del almacén. NULL = todo el alcance superior.';
COMMENT ON COLUMN public.app_wapi_envio_log.id_almacen IS
  'Alcance con el que se envió esta fila (para reanudar con el mismo alcance).';
COMMENT ON COLUMN public.app_wapi_envio_log.id_ubicacion IS
  'Alcance con el que se envió esta fila (para reanudar con el mismo alcance).';

-- ----------------------------------------------------------------------------
-- Verificación manual (NO se ejecuta automáticamente):
--
--   SELECT table_name, column_name, data_type, is_nullable
--     FROM information_schema.columns
--    WHERE table_schema = 'public'
--      AND table_name IN ('app_wapi_programacion', 'app_wapi_envio_log')
--      AND column_name IN ('id_almacen', 'id_ubicacion')
--    ORDER BY table_name, column_name;
-- ----------------------------------------------------------------------------
