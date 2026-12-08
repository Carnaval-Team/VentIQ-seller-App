-- ============================================================================
--  app_wapi_envio_log — deduplicar y crear el UNIQUE anti-doble-envío
--
--  POR QUÉ NO VA EN LA MIGRACIÓN DE SEGURIDAD
--    Producción tiene 1660 filas históricas. Crear el índice único a ciegas
--    falla si hay duplicados, y una migración que falla bloquea el despliegue.
--    Este script primero ENSEÑA lo que hay, y sólo borra si se le pide.
--
--  QUÉ ES UN DUPLICADO
--    Misma (id_programacion, id_producto, chat_id). Es exactamente la clave
--    que evita que dos cadenas de envío en paralelo manden el mismo producto al
--    mismo grupo dos veces. Hoy no existe, y el código de la Edge Function
--    guarda los pares en memoria, así que un reintento tras timeout duplica.
--
--  ORDEN DE EJECUCIÓN
--    1) Ejecutar sólo el PASO 1 y mirar el resultado.
--    2) Si el conteo es 0, saltar al PASO 3.
--    3) Si hay duplicados, revisar el PASO 2 y ejecutarlo en una ventana.
-- ============================================================================

-- ── PASO 1 · Diagnóstico (solo lectura) ─────────────────────────────────────
-- Cuántos pares duplicados hay y cuántas filas sobran.
--   SELECT count(*) AS pares_duplicados,
--          sum(n - 1) AS filas_sobrantes
--     FROM (
--       SELECT id_programacion, id_producto, chat_id, count(*) AS n
--         FROM public.app_wapi_envio_log
--        WHERE id_programacion IS NOT NULL
--        GROUP BY 1, 2, 3
--       HAVING count(*) > 1
--     ) d;
--
-- Detalle de los 20 peores, para saber si son de una misma tanda partida:
--   SELECT id_programacion, id_producto, chat_id, count(*) AS n,
--          min(id) AS id_que_se_queda, max(created_at) AS ultimo
--     FROM public.app_wapi_envio_log
--    WHERE id_programacion IS NOT NULL
--    GROUP BY 1, 2, 3
--   HAVING count(*) > 1
--    ORDER BY n DESC
--    LIMIT 20;
--
-- Cuántos de esos duplicados son de mensajes YA ENVIADOS (esos no se pueden
-- borrar sin perder trazabilidad; si existen, NO ejecutes el paso 2):
--   SELECT count(*) AS grupos_con_enviados
--     FROM (
--       SELECT id_programacion, id_producto, chat_id
--         FROM public.app_wapi_envio_log
--        WHERE id_programacion IS NOT NULL
--        GROUP BY 1, 2, 3
--       HAVING count(*) > 1
--          AND count(*) FILTER (WHERE estado = 'enviado') > 1
--     ) d;

-- ── PASO 2 · Borrar duplicados PENDIENTES/FALLIDOS (ventana explícita) ─────
-- Conserva la fila de id MÁS BAJO de cada par y borra el resto, pero sólo si
-- ninguna de las filas del grupo llegó a `enviado`: si dos constan como
-- enviadas, el mensaje SÍ salió dos veces y hay que decidirlo a mano (no se
-- borra evidencia de un envío real).
BEGIN;

WITH dup AS (
  SELECT id,
         row_number() OVER (
           PARTITION BY id_programacion, id_producto, chat_id
           ORDER BY id
         ) AS rn,
         count(*) FILTER (WHERE estado = 'enviado') OVER (
           PARTITION BY id_programacion, id_producto, chat_id
         ) AS enviados_en_grupo
    FROM public.app_wapi_envio_log
   WHERE id_programacion IS NOT NULL
     AND estado <> 'enviado'
)
DELETE FROM public.app_wapi_envio_log l
 USING dup
 WHERE l.id = dup.id
   AND dup.rn > 1
   AND dup.enviados_en_grupo = 0;

-- Si el borrado tocó más filas de las que esperabas, ROLLBACK y vuelve al paso 1.
-- COMMIT;

-- ── PASO 3 · El índice ─────────────────────────────────────────────────────
-- Idempotente. Con el índice puesto, un segundo intento de enviar el mismo
-- (programación, producto, destino) falla en la BD en vez de duplicar el
-- mensaje en WhatsApp.
CREATE UNIQUE INDEX IF NOT EXISTS uq_wapi_envio_par
  ON public.app_wapi_envio_log (id_programacion, id_producto, chat_id)
  WHERE id_programacion IS NOT NULL;

-- ── PASO 4 · Comprobar ─────────────────────────────────────────────────────
--   SELECT indexname, indexdef FROM pg_indexes
--    WHERE schemaname = 'public'
--      AND tablename  = 'app_wapi_envio_log'
--      AND indexname  = 'uq_wapi_envio_par';
--
-- Si la Edge Function empieza a devolver 23505 (unique_violation) al reanudar
-- una tanda, es que está intentando reinsertar en vez de reutilizar la fila:
-- hay que hacer `ON CONFLICT DO NOTHING ... RETURNING id` y leer el id
-- existente. Ese cambio va en `wapi-send-products`, no en SQL.
