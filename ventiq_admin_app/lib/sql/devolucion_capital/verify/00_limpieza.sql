-- ============================================================================
-- verify/00_limpieza.sql — fase 0, solo lectura
--
-- Estado esperado justo después de 00_limpieza_newa.sql, antes de cargar
-- datos nuevos: tablas FDI en cero, respaldo fdi_bak_d14 cuadrado con el
-- manifiesto, esquema (función de 11 args, RLS, triggers) todavía en pie.
-- Si una comprobación falla, la segunda sentencia aborta.
-- ============================================================================

DROP TABLE IF EXISTS pg_temp._fdi_d14_verify;

CREATE TEMP TABLE _fdi_d14_verify AS
WITH tablas AS (
    SELECT c.relname
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relkind = 'r'
       AND c.relname LIKE 'fdi\_%' ESCAPE '\'
),
checks AS (
    SELECT 1 AS n,
           'esquema fdi_bak_d14' AS chequeo,
           'existe' AS esperado,
           CASE WHEN EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'fdi_bak_d14')
                THEN 'existe' ELSE 'ausente' END AS actual,
           EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'fdi_bak_d14') AS ok

    UNION ALL
    SELECT 2,
           'manifiesto',
           'presente',
           CASE WHEN to_regclass('fdi_bak_d14._manifest') IS NOT NULL
                THEN 'presente' ELSE 'ausente' END,
           to_regclass('fdi_bak_d14._manifest') IS NOT NULL

    UNION ALL
    SELECT 3,
           'cada tabla FDI tiene copia',
           '0 sin copia',
           (SELECT count(*)::text
              FROM tablas t
             WHERE to_regclass('fdi_bak_d14.' || t.relname) IS NULL),
           NOT EXISTS (
               SELECT 1 FROM tablas t
                WHERE to_regclass('fdi_bak_d14.' || t.relname) IS NULL
           )

    UNION ALL
    SELECT 4,
           'copia = manifiesto',
           '0 descuadres',
           (SELECT count(*)::text
              FROM fdi_bak_d14._manifest m
             WHERE m.tabla NOT LIKE '#%'
               AND (xpath(
                        '/row/c/text()',
                        query_to_xml(
                            format('SELECT count(*) AS c FROM fdi_bak_d14.%I', m.tabla),
                            false, true, '')))[1]::text::bigint <> m.filas),
           NOT EXISTS (
               SELECT 1
                 FROM fdi_bak_d14._manifest m
                WHERE m.tabla NOT LIKE '#%'
                  AND (xpath(
                           '/row/c/text()',
                           query_to_xml(
                               format('SELECT count(*) AS c FROM fdi_bak_d14.%I', m.tabla),
                               false, true, '')))[1]::text::bigint <> m.filas
           )

    UNION ALL
    SELECT 5,
           'tablas FDI vacías',
           '0 con filas',
           (SELECT count(*)::text
              FROM tablas t
             WHERE (xpath(
                        '/row/c/text()',
                        query_to_xml(
                            format('SELECT count(*) AS c FROM public.%I', t.relname),
                            false, true, '')))[1]::text::bigint <> 0),
           NOT EXISTS (
               SELECT 1 FROM tablas t
                WHERE (xpath(
                           '/row/c/text()',
                           query_to_xml(
                               format('SELECT count(*) AS c FROM public.%I', t.relname),
                               false, true, '')))[1]::text::bigint <> 0
           )

    UNION ALL
    SELECT 6,
           'costos de recepción desligados',
           '0',
           (SELECT count(*)::text
              FROM public.app_dat_recepcion_producto_costo
             WHERE id_compra_recepcion IS NOT NULL
                OR id_ajuste IS NOT NULL),
           NOT EXISTS (
               SELECT 1 FROM public.app_dat_recepcion_producto_costo
                WHERE id_compra_recepcion IS NOT NULL
                   OR id_ajuste IS NOT NULL
           )

    UNION ALL
    SELECT 7,
           'recepciones sin huella FDI',
           '0',
           (SELECT count(*)::text
              FROM public.app_dat_operacion_recepcion
             WHERE fdi_idempotency_key IS NOT NULL
                OR fdi_solicitud IS NOT NULL),
           NOT EXISTS (
               SELECT 1 FROM public.app_dat_operacion_recepcion
                WHERE fdi_idempotency_key IS NOT NULL
                   OR fdi_solicitud IS NOT NULL
           )

    UNION ALL
    SELECT 8,
           'respaldo de costos',
           (SELECT filas::text FROM fdi_bak_d14._manifest
             WHERE tabla = '#recepcion_producto_costo'),
           (SELECT count(*)::text FROM fdi_bak_d14.recepcion_producto_costo),
           (SELECT (SELECT count(*) FROM fdi_bak_d14.recepcion_producto_costo) = m.filas
              FROM fdi_bak_d14._manifest m
             WHERE m.tabla = '#recepcion_producto_costo')

    UNION ALL
    SELECT 9,
           'respaldo de huella en recepción',
           (SELECT filas::text FROM fdi_bak_d14._manifest
             WHERE tabla = '#operacion_recepcion_fdi'),
           (SELECT count(*)::text FROM fdi_bak_d14.operacion_recepcion_fdi),
           (SELECT (SELECT count(*) FROM fdi_bak_d14.operacion_recepcion_fdi) = m.filas
              FROM fdi_bak_d14._manifest m
             WHERE m.tabla = '#operacion_recepcion_fdi')

    UNION ALL
    SELECT 10,
           'fn_fdi_crear_liquidacion',
           '1 firma de 11 args',
           (SELECT count(*)::text || ' firma(s)'
              FROM pg_proc p
              JOIN pg_namespace ns ON ns.oid = p.pronamespace
             WHERE ns.nspname = 'public'
               AND p.proname = 'fn_fdi_crear_liquidacion'),
           (SELECT count(*) = 1 AND bool_and(p.pronargs = 11)
              FROM pg_proc p
              JOIN pg_namespace ns ON ns.oid = p.pronamespace
             WHERE ns.nspname = 'public'
               AND p.proname = 'fn_fdi_crear_liquidacion')

    UNION ALL
    SELECT 11,
           'satélite de isotanque sigue',
           'existe',
           CASE WHEN to_regclass('public.fdi_dat_liquidacion_combustible') IS NOT NULL
                THEN 'existe' ELSE 'ausente' END,
           to_regclass('public.fdi_dat_liquidacion_combustible') IS NOT NULL

    UNION ALL
    SELECT 12,
           'RLS activo en todas las fdi_*',
           '0 sin RLS',
           (SELECT count(*)::text
              FROM pg_class c
              JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'public'
               AND c.relkind = 'r'
               AND c.relname LIKE 'fdi\_%' ESCAPE '\'
               AND NOT c.relrowsecurity),
           NOT EXISTS (
               SELECT 1
                 FROM pg_class c
                 JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public'
                  AND c.relkind = 'r'
                  AND c.relname LIKE 'fdi\_%' ESCAPE '\'
                  AND NOT c.relrowsecurity
           )

    UNION ALL
    SELECT 13,
           'triggers de usuario como antes del reset',
           '0 cambiados',
           (SELECT count(*)::text
              FROM pg_trigger t
              JOIN pg_class c ON c.oid = t.tgrelid
              JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE n.nspname = 'public'
               AND c.relname LIKE 'fdi\_%' ESCAPE '\'
               AND NOT t.tgisinternal
               AND t.tgenabled <> 'O'
               AND NOT EXISTS (
                   SELECT 1 FROM fdi_bak_d14._triggers_off o
                    WHERE o.tgrelid = t.tgrelid
                      AND o.tgname = t.tgname
               )),
           NOT EXISTS (
               SELECT 1
                 FROM pg_trigger t
                 JOIN pg_class c ON c.oid = t.tgrelid
                 JOIN pg_namespace n ON n.oid = c.relnamespace
                WHERE n.nspname = 'public'
                  AND c.relname LIKE 'fdi\_%' ESCAPE '\'
                  AND NOT t.tgisinternal
                  AND t.tgenabled <> 'O'
                  AND NOT EXISTS (
                      SELECT 1 FROM fdi_bak_d14._triggers_off o
                       WHERE o.tgrelid = t.tgrelid
                         AND o.tgname = t.tgname
                  )
           )

    UNION ALL
    SELECT 14,
           'el aporte sigue sin poder borrarse',
           'guarda presente',
           CASE WHEN position(
                    'Un aporte no se borra' IN pg_get_functiondef(
                        'public.fn_fdi_aporte_validar()'::regprocedure)) > 0
                THEN 'guarda presente' ELSE 'guarda ausente' END,
           position(
               'Un aporte no se borra' IN pg_get_functiondef(
                   'public.fn_fdi_aporte_validar()'::regprocedure)) > 0

    UNION ALL
    SELECT 16,
           'el manifiesto nombra cada tabla viva',
           '0 fuera',
           (SELECT count(*)::text
              FROM tablas t
             WHERE NOT EXISTS (
                 SELECT 1 FROM fdi_bak_d14._manifest m WHERE m.tabla = t.relname
             )),
           NOT EXISTS (
               SELECT 1 FROM tablas t
                WHERE NOT EXISTS (
                    SELECT 1 FROM fdi_bak_d14._manifest m WHERE m.tabla = t.relname
                )
           )

    UNION ALL
    SELECT 15,
           'testigos operativos guardados',
           '3',
           (SELECT count(*)::text FROM fdi_bak_d14._testigos
             WHERE tabla IN (
                 'app_dat_producto',
                 'app_dat_inventario_productos',
                 'app_dat_operaciones')),
           (SELECT count(*) = 3 FROM fdi_bak_d14._testigos
             WHERE tabla IN (
                 'app_dat_producto',
                 'app_dat_inventario_productos',
                 'app_dat_operaciones'))
)
SELECT n, chequeo, esperado, actual, ok FROM checks;

DO $verify$
DECLARE
    v_detalle text;
BEGIN
    IF to_regclass('pg_temp._fdi_d14_verify') IS NULL THEN
        RAISE EXCEPTION 'verify fase 0: no se armó el cuadro de comprobaciones';
    END IF;
    IF EXISTS (SELECT 1 FROM _fdi_d14_verify WHERE ok IS NOT TRUE) THEN
        SELECT string_agg(
                   format('%s: esperaba %s, hay %s', chequeo, esperado, coalesce(actual, 'null')),
                   E'\n' ORDER BY n)
          INTO v_detalle
          FROM _fdi_d14_verify
         WHERE ok IS NOT TRUE;
        RAISE EXCEPTION E'verify fase 0\n%', v_detalle;
    END IF;
END;
$verify$;

SELECT n, chequeo, esperado, actual, ok
  FROM _fdi_d14_verify
 ORDER BY n;
