-- =============================================================================
-- Permiso que falta para que el Admin cambie el almacén de un TPV.
--
-- ESTADO: APLICADO EN NEWA (2026-12-28). PENDIENTE DE APLICAR EN MAIN.
--
-- Síntoma reportado (producción):
--   { "code": "42501",
--     "hint": "GRANT UPDATE ON public.app_dat_tpv TO authenticated;",
--     "message": "permission denied for table app_dat_tpv" }
--
-- Causa:
--   `TpvService.updateTpv` (ventiq_admin_app/lib/services/tpv_service.dart)
--   actualiza en el mismo PATCH `denominacion` e `id_almacen`. El M01 R0c
--   (sql_updates/m01_fase3c_operativas_config.sql) revocó el UPDATE de toda
--   la tabla y dejó UPDATE por columna solo para denominacion,
--   modo_servicentro y servicentro_columnas. `id_almacen` quedó fuera.
--
--   Comprobado en main y newa:
--     has_table_privilege('authenticated', 'public.app_dat_tpv', 'UPDATE') -> false
--     has_column_privilege('authenticated', 'public.app_dat_tpv',
--                          'id_almacen', 'UPDATE') -> false
--   Una política RLS no sustituye el GRANT: Postgres responde 42501 antes de
--   evaluarla. El PATCH que solo cambiaba `denominacion` sí pasaba; el cambio
--   del Admin del 2026-12-14 (commit b7f48256) añadió `id_almacen` al PATCH.
--
-- Arreglo:
--   Conceder UPDATE solo de la columna `id_almacen` a authenticated. No se
--   concede UPDATE de la tabla: `id`, `id_tienda` y `created_at` siguen sin
--   poder modificarse por esta vía.
--
--   La política m01_tpv_actualizar ya acota qué filas se pueden cambiar:
--     USING      fn_config_tienda_puede_escribir(id_tienda)
--     WITH CHECK fn_config_tienda_puede_escribir(id_tienda)
--                AND (id_almacen IS NULL
--                     OR fn_m01_personal_tienda_de_almacen(id_almacen) = id_tienda)
--   Así un Dueño/Gerente/Superadmin solo puede asignar el TPV a un almacén
--   de su misma tienda. No se toca anon.
-- =============================================================================

BEGIN;

GRANT UPDATE (id_almacen) ON TABLE public.app_dat_tpv TO authenticated;

COMMIT;

-- =============================================================================
-- Verificación (solo lectura)
-- =============================================================================

-- Debe dar true.
SELECT has_column_privilege(
           'authenticated', 'public.app_dat_tpv', 'id_almacen', 'UPDATE'
       ) AS authenticated_puede_update_id_almacen;

-- Debe seguir dando false: no se concedió UPDATE de toda la tabla.
SELECT has_table_privilege(
           'authenticated', 'public.app_dat_tpv', 'UPDATE'
       ) AS authenticated_puede_update_tabla;

-- Debe seguir dando false: las columnas estructurales no son editables.
SELECT has_column_privilege(
           'authenticated', 'public.app_dat_tpv', 'id_tienda', 'UPDATE'
       ) AS authenticated_puede_update_id_tienda,
       has_column_privilege(
           'authenticated', 'public.app_dat_tpv', 'id', 'UPDATE'
       ) AS authenticated_puede_update_id,
       has_column_privilege(
           'authenticated', 'public.app_dat_tpv', 'created_at', 'UPDATE'
       ) AS authenticated_puede_update_created_at;

-- Debe seguir dando false: anon no debe escribir en el TPV.
SELECT has_column_privilege(
           'anon', 'public.app_dat_tpv', 'id_almacen', 'UPDATE'
       ) AS anon_puede_update_id_almacen;

-- La política que decide qué filas y almacenes se pueden cambiar sigue en su sitio.
SELECT policyname, cmd, qual, with_check
FROM pg_policies
WHERE schemaname = 'public' AND tablename = 'app_dat_tpv'
ORDER BY policyname;

-- Inventario de columnas actualizables por authenticated.
SELECT a.attname,
       has_column_privilege('authenticated', c.oid, a.attnum, 'UPDATE') AS puede_update
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
WHERE n.nspname = 'public' AND c.relname = 'app_dat_tpv'
ORDER BY a.attnum;
