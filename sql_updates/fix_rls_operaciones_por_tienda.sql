-- ============================================================================
-- Optimizar RLS: fn_config_tienda_puede_leer(id_tienda) se evalúa POR FILA
-- ============================================================================
-- Medición en producción (cluster main, PG 17.4, 2026-12-04):
--
--   a) SQL directo en el editor / MCP  -> 160 ms   (rol con rolbypassrls = true;
--                                                    RLS NO se aplica)
--   b) Un subplan correlacionado por fila sobre 188.573 filas -> 552 ms
--      (sería el coste de UN solo EXISTS de los ~11 que encadena la función)
--   c) La app entra como `authenticated` (statement_timeout = 8 s) -> 57014
--
-- Causa: la policy `m01_operaciones_leer` de app_dat_operaciones usa
--     fn_config_tienda_puede_leer(id_tienda)
-- como qual. El argumento depende de cada fila, así que PostgreSQL no puede
-- cachear el resultado: ejecuta la función 188.573 veces. Y como la función es
-- SECURITY DEFINER, el planificador NO puede inlinearla, así que cada llamada
-- es opaca y ejecuta su propio cuerpo: 1 función anidada + ~11 EXISTS.
--
-- Arreglo: calcular el conjunto de tiendas legibles UNA vez por consulta
-- (InitPlan) y dejar el qual como comparación de arrays, que además usa
-- idx_operaciones_tienda. Medido con la forma equivalente:
--     InitPlan 1 (una vez) + Index Only Scan -> 188.576 filas en 48 ms
--
-- Semántica: el helper reproduce exactamente fn_config_tienda_puede_leer
-- (dueño, gerente, superadmin activo nivel 1, supervisor, auditor, vendedor por
-- TPV, almacenero, jefe de cocina, RRHH, trabajador). No amplía ni recorta
-- accesos.
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 1) Helper: tiendas que el usuario autenticado puede LEER (sin argumento)
-- ---------------------------------------------------------------------------
-- Sin argumentos: el planificador lo evalúa una sola vez por consulta.
CREATE OR REPLACE FUNCTION public.fn_config_tiendas_legibles()
RETURNS SETOF bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog'
AS $function$
    SELECT t.id
      FROM public.app_dat_tienda t
     WHERE auth.uid() IS NOT NULL
       AND (
           EXISTS (SELECT 1 FROM public.app_dat_dueno d
                    WHERE d.id_tienda = t.id AND d.uuid = auth.uid())
        OR EXISTS (SELECT 1 FROM public.app_dat_gerente g
                    WHERE g.id_tienda = t.id AND g.uuid = auth.uid())
        OR EXISTS (SELECT 1 FROM public.app_dat_superadmin s
                    WHERE s.uuid = auth.uid() AND s.activo AND s.nivel_acceso = 1)
        OR EXISTS (SELECT 1 FROM public.app_dat_supervisor sp
                    WHERE sp.id_tienda = t.id AND sp.uuid = auth.uid())
        OR EXISTS (SELECT 1 FROM public.auditor a
                    WHERE a.id_tienda = t.id AND a.uuid = auth.uid())
        OR EXISTS (SELECT 1 FROM public.app_dat_vendedor v
                     JOIN public.app_dat_tpv tp ON tp.id = v.id_tpv
                    WHERE tp.id_tienda = t.id AND v.uuid = auth.uid())
        OR EXISTS (SELECT 1 FROM public.app_dat_almacenero am
                     JOIN public.app_dat_almacen al ON al.id = am.id_almacen
                    WHERE al.id_tienda = t.id AND am.uuid = auth.uid()
                      AND al.deleted_at IS NULL)
        OR EXISTS (SELECT 1 FROM public.app_dat_jefe_cocina j
                     JOIN public.app_dat_cocina co ON co.id = j.id_cocina
                    WHERE co.id_tienda = t.id AND j.uuid = auth.uid()
                      AND co.deleted_at IS NULL)
        OR EXISTS (SELECT 1 FROM public.app_dat_recursos_humanos rh
                    WHERE rh.id_tienda = t.id AND rh.uuid = auth.uid())
        OR EXISTS (SELECT 1 FROM public.app_dat_trabajadores tr
                    WHERE tr.id_tienda = t.id AND tr.uuid = auth.uid())
       );
$function$;

REVOKE ALL ON FUNCTION public.fn_config_tiendas_legibles() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_config_tiendas_legibles() TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2) Sustituir el qual por fila en app_dat_operaciones (SELECT)
-- ---------------------------------------------------------------------------
-- `= ANY (ARRAY(SELECT ...))` produce un InitPlan evaluado UNA vez y un
-- Index Cond sobre idx_operaciones_tienda. Verificado con EXPLAIN: 48 ms.
DROP POLICY IF EXISTS m01_operaciones_leer ON public.app_dat_operaciones;
CREATE POLICY m01_operaciones_leer
    ON public.app_dat_operaciones
    FOR SELECT
    TO authenticated
    USING (id_tienda = ANY (ARRAY(SELECT public.fn_config_tiendas_legibles())));

COMMIT;

-- ============================================================================
-- VERIFICACIÓN
-- ============================================================================

-- 1) Equivalencia con la función vieja. Ejecutar AUTENTICADO como cada tipo de
--    rol (dueño, gerente, vendedor, almacenero, superadmin, y un usuario ajeno).
--    `discrepancias` debe ser 0 en todos los casos.
SELECT count(*) AS discrepancias
FROM public.app_dat_tienda t
WHERE public.fn_config_tienda_puede_leer(t.id)
   <> (t.id IN (SELECT public.fn_config_tiendas_legibles()));

-- 2) El plan debe mostrar InitPlan + Index Scan, no una llamada por fila.
--    Ejecutar autenticado (o con `set role authenticated` + request.jwt.claims).
EXPLAIN (ANALYZE, COSTS OFF, BUFFERS OFF)
SELECT id, observaciones
FROM public.app_dat_operaciones
WHERE observaciones ILIKE '%Número de transacción%'
  AND observaciones ILIKE '%MM605GT9Z7987%';

-- ============================================================================
-- PENDIENTE RELACIONADO (no incluido aquí, requiere decisión)
-- ============================================================================
-- `app_dat_pago_venta` tiene DOS policies permisivas para SELECT:
--   * "Open access to pago_venta"  -> qual `true`, roles {public}
--   * "pago_venta_admin_select"    -> fn_user_can_access_tienda(
--                                        fn_get_tienda_by_operacion_venta(...))
-- Al ser permisivas se combinan con OR, así que `true` gana y la cara no se
-- ejecuta. Quitar la primera reactiva la segunda: 139k filas con DOS funciones
-- opacas por fila, peor que este caso. Debe migrarse al mismo patrón de array
-- EN EL MISMO CAMBIO que se cierre el acceso abierto.
--
-- `app_dat_operacion_venta` está igual (policy ALL `true` para {public}).
-- Además `anon` conserva SELECT/INSERT/UPDATE sobre ambas tablas: cualquiera
-- con la anon key lee y escribe las 141k ventas y 139k pagos.
-- ============================================================================
