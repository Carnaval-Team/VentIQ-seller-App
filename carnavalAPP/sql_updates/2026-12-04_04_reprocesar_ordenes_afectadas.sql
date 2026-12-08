-- ============================================================================
-- Reproceso de las órdenes de Carnaval que quedaron sin operación
-- ============================================================================
-- Requiere haber aplicado 2026-12-04_01 (fix DEFINER).
-- Requiere haber creado 2026-12-04_03 (función de reparación).
--
-- Contexto al 2026-12-04:
--   Órdenes sin operación tipo 2 desde el corte del 2026-12-02 14:45 (-05):
--   6486, 6488, 6489, 6490, 6491, 6492, 6493, 6494, 6495.
--   La 6487 ya tiene la 196896: la función la detecta y no la toca.
--
-- Decisiones ya tomadas por la función:
--   * 6491 está "Cancelado" -> devuelve estado no procesable y no crea nada.
--     Si se quiere registrar igual, hay que decidirlo aparte.
--   * 6489 es del proveedor 42 (tienda 196), no del 38 (tienda 177).
--   * Las que están "En Revision" (6486, 6488, 6492) SÍ se procesan: el
--     trigger original admite ese estado.
--
-- Ejecutar SIEMPRE el paso 1 primero y revisar la salida.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- PASO 1 — Simulación (no escribe nada)
-- ----------------------------------------------------------------------------
SELECT o.id,
       o.created_at,
       o.created_time,
       o.status,
       o.proveedores,
       o.user_id,
       carnavalapp.fn_reparar_operacion_orden_carnaval(o.id, true) AS simulacion
  FROM carnavalapp."Orders" o
 WHERE (o.created_at + o.created_time) >= timestamp '2026-12-02 14:45:00'
   AND NOT EXISTS (
         SELECT 1
           FROM public.app_dat_operaciones x
          WHERE x.id_carnaval_order = o.id
            AND x.id_tipo_operacion = 2)
 ORDER BY o.id;


-- ----------------------------------------------------------------------------
-- PASO 2 — Ejecución real
-- ----------------------------------------------------------------------------
-- Revisar la salida del paso 1. Si todo cuadra, ejecutar este bloque.
-- ----------------------------------------------------------------------------
BEGIN;

SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

SELECT o.id,
       carnavalapp.fn_reparar_operacion_orden_carnaval(o.id, false) AS resultado
  FROM carnavalapp."Orders" o
 WHERE (o.created_at + o.created_time) >= timestamp '2026-12-02 14:45:00'
   AND NOT EXISTS (
         SELECT 1
           FROM public.app_dat_operaciones x
          WHERE x.id_carnaval_order = o.id
            AND x.id_tipo_operacion = 2)
 ORDER BY o.id;

-- Verificar ANTES de confirmar: todas deben tener operación tipo 2
DO $check$
DECLARE
    v_faltan integer;
BEGIN
    SELECT count(*) INTO v_faltan
      FROM carnavalapp."Orders" o
     WHERE (o.created_at + o.created_time) >= timestamp '2026-12-02 14:45:00'
       AND o.status IN ('Creado', 'Pendiente de Pago', 'Nuevo', 'En Revision')
       AND NOT EXISTS (
             SELECT 1
               FROM public.app_dat_operaciones x
              WHERE x.id_carnaval_order = o.id
                AND x.id_tipo_operacion = 2);

    IF v_faltan > 0 THEN
        RAISE EXCEPTION
            'Quedan % ordenes procesables sin operacion: se hace ROLLBACK. Revisar el paso 1',
            v_faltan;
    END IF;

    RAISE NOTICE 'OK: todas las ordenes procesables tienen operacion';
END;
$check$;

COMMIT;

-- ----------------------------------------------------------------------------
-- Si algo no cuadra, en lugar de COMMIT:
--   ROLLBACK;
-- ----------------------------------------------------------------------------


-- ----------------------------------------------------------------------------
-- PASO 3 — Verificación posterior (solo lectura)
-- ----------------------------------------------------------------------------
SELECT o.id,
       o.status,
       (SELECT x.id
          FROM public.app_dat_operaciones x
         WHERE x.id_carnaval_order = o.id
           AND x.id_tipo_operacion = 2
         ORDER BY x.id
         LIMIT 1) AS operacion,
       (SELECT v.importe_total
          FROM public.app_dat_operacion_venta v
         WHERE v.id_operacion = (SELECT x.id
                                   FROM public.app_dat_operaciones x
                                  WHERE x.id_carnaval_order = o.id
                                    AND x.id_tipo_operacion = 2
                                  ORDER BY x.id
                                  LIMIT 1)) AS importe_venta,
       (SELECT count(*)
          FROM public.app_dat_extraccion_productos e
         WHERE e.id_operacion = (SELECT x.id
                                   FROM public.app_dat_operaciones x
                                  WHERE x.id_carnaval_order = o.id
                                    AND x.id_tipo_operacion = 2
                                  ORDER BY x.id
                                  LIMIT 1)) AS lineas_extraccion,
       o.total AS total_orden
  FROM carnavalapp."Orders" o
 WHERE o.id BETWEEN 6486 AND 6495
 ORDER BY o.id;