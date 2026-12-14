-- ============================================================================
--  Verificación de solo lectura · fn_wapi_catalogo_tienda (fase 1)
--  Fecha: 2026-12-14
--  Plan: docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md
--
--  Uso: ejecutar el archivo COMPLETO (psql o el editor SQL). Todo va dentro de
--  una transacción que termina en ROLLBACK: no modifica datos persistentes (la
--  tabla temporal desaparece con el rollback).
--
--  La última consulta lista los chequeos. Si alguna fila sale con
--  `resultado = 'FALLA'`, la fase NO está cerrada: hay que corregir la RPC y
--  repetir. La fila RESUMEN (orden 999) resume el conteo.
--
--  Entorno: newa (14 tiendas). Tienda 42 = catálogo de 134 vendibles;
--  tienda 4 = 2 almacenes (3 "Principal", 5 "bar") con 1 ubicación cada uno
--  (3 y 5). Los ids se usan solo como caso de prueba: si newa cambia, ajustar.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _wapi_verif (
    orden     integer,
    cheque    text,
    resultado text,
    detalle   text
) ON COMMIT DROP;

-- ── 1 · Firma exacta ────────────────────────────────────────────────────────
INSERT INTO _wapi_verif
SELECT 10,
       'firma exacta (10 parámetros, defaults del contrato)',
       CASE WHEN (SELECT count(*)
                    FROM pg_proc p
                    JOIN pg_namespace n ON n.oid = p.pronamespace
                   WHERE n.nspname = 'public'
                     AND p.proname = 'fn_wapi_catalogo_tienda'
                     AND pg_get_function_identity_arguments(p.oid) =
                         'p_id_tienda bigint, p_id_almacen bigint, p_id_ubicacion bigint, p_ids bigint[], p_busqueda text, p_id_categoria bigint, p_solo_disponibles boolean, p_solo_con_imagen boolean, p_limite integer, p_offset integer'
                     AND p.pronargdefaults = 9) = 1
            THEN 'OK' ELSE 'FALLA' END,
       COALESCE((SELECT string_agg(pg_get_function_identity_arguments(p.oid), ' | ')
                   FROM pg_proc p
                   JOIN pg_namespace n ON n.oid = p.pronamespace
                  WHERE n.nspname = 'public'
                    AND p.proname = 'fn_wapi_catalogo_tienda'), '<no existe>');

-- ── 2 · Columnas de salida: 29, en orden, con nombre y tipo ────────────────
INSERT INTO _wapi_verif
WITH f AS (
    SELECT p.*
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'fn_wapi_catalogo_tienda'
), cols AS (
    SELECT array_agg(f.proargnames[i] ORDER BY i)                       AS nombres,
           array_agg(format_type(f.proallargtypes[i], NULL) ORDER BY i) AS tipos
      FROM f,
           generate_subscripts(f.proargnames, 1) AS i
     WHERE f.proargmodes[i] = 't'
)
SELECT 11,
       'columnas de salida (29, nombre y tipo, en orden)',
       CASE WHEN (SELECT nombres FROM cols) = ARRAY[
                'id_producto','sku','denominacion','descripcion','imagen',
                'id_categoria','categoria_nombre','id_subcategoria','subcategoria_nombre',
                'presentacion_base','precio_cup','precio_usd',
                'promo_id','promo_nombre','promo_codigo','promo_tipo','promo_valor',
                'promo_min_compra','promo_requiere_medio_pago',
                'promo_precio_cup','promo_precio_usd','promo_incondicional',
                'cantidad','cantidad_base','stock_texto','stock_desglose',
                'stock_conocido','tiene_stock','total_count']
            AND (SELECT tipos FROM cols) = ARRAY[
                'bigint','text','text','text','text',
                'bigint','text','bigint','text',
                'text','numeric','numeric',
                'bigint','text','text','text','numeric',
                'numeric','boolean',
                'numeric','numeric','boolean',
                'numeric','numeric','text','jsonb',
                'boolean','boolean','bigint']
            THEN 'OK' ELSE 'FALLA' END,
       'nombres=' || COALESCE((SELECT array_to_string(nombres, ',') FROM cols), '<sin columnas>')
       || ' · tipos=' || COALESCE((SELECT array_to_string(tipos, ',') FROM cols), '<sin columnas>');

-- ── 3 · Privilegios: anon NO; authenticated y service_role SÍ ──────────────
INSERT INTO _wapi_verif
SELECT 12,
       'privilegios (anon=false, authenticated=true, service_role=true)',
       CASE WHEN NOT has_function_privilege(
                        'anon',
                        'public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)',
                        'execute')
                 AND has_function_privilege(
                        'authenticated',
                        'public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)',
                        'execute')
                 AND has_function_privilege(
                        'service_role',
                        'public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)',
                        'execute')
            THEN 'OK' ELSE 'FALLA' END,
       'anon=' || has_function_privilege('anon',
                    'public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)',
                    'execute')::text
       || ', authenticated=' || has_function_privilege('authenticated',
                    'public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)',
                    'execute')::text
       || ', service_role=' || has_function_privilege('service_role',
                    'public.fn_wapi_catalogo_tienda(bigint,bigint,bigint,bigint[],text,bigint,boolean,boolean,integer,integer)',
                    'execute')::text;

-- ── 4 · SECURITY DEFINER + search_path fijo ───────────────────────────────
INSERT INTO _wapi_verif
SELECT 13,
       'security definer + search_path fijo',
       CASE WHEN EXISTS (SELECT 1
                           FROM pg_proc p
                           JOIN pg_namespace n ON n.oid = p.pronamespace
                          WHERE n.nspname = 'public'
                            AND p.proname = 'fn_wapi_catalogo_tienda'
                            AND p.prosecdef
                            AND p.proconfig::text LIKE '%search_path=public, pg_catalog%')
            THEN 'OK' ELSE 'FALLA' END,
       COALESCE((SELECT 'secdef=' || p.prosecdef::text
                        || ' proconfig=' || COALESCE(p.proconfig::text, '<null>')
                   FROM pg_proc p
                   JOIN pg_namespace n ON n.oid = p.pronamespace
                  WHERE n.nspname = 'public'
                    AND p.proname = 'fn_wapi_catalogo_tienda'), '<no existe>');

-- ── 5 · total_count exacto y paginación (tienda 42) ────────────────────────
INSERT INTO _wapi_verif
SELECT 20,
       'total_count exacto y página de 5 (tienda 42)',
       CASE WHEN (SELECT max(total_count)
                    FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 5, 0))
                 = (SELECT count(*) FROM public.app_dat_producto
                     WHERE id_tienda = 42 AND deleted_at IS NULL AND es_vendible)
                 AND (SELECT count(*)
                        FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 5, 0)) = 5
            THEN 'OK' ELSE 'FALLA' END,
       'rpc_total=' || COALESCE((SELECT max(total_count)::text
                                   FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 5, 0)), '<sin filas>')
       || ' manual=' || (SELECT count(*)::text FROM public.app_dat_producto
                          WHERE id_tienda = 42 AND deleted_at IS NULL AND es_vendible)
       || ' filas_pagina=' || (SELECT count(*)::text
                                 FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 5, 0));

-- ── 6 · Precio: paridad con app_v_precio_venta_base_vigente (todas) ───────
INSERT INTO _wapi_verif
SELECT 21,
       'precio_cup / precio_usd = app_v_precio_venta_base_vigente',
       CASE WHEN count(*) = 0 THEN 'OK' ELSE 'FALLA' END,
       count(*)::text || ' discrepancias sobre '
       || (SELECT count(*)::text
             FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0))
       || ' filas'
  FROM (
        SELECT f.id_producto
          FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0) f
          LEFT JOIN public.app_v_precio_venta_base_vigente pv ON pv.id_producto = f.id_producto
         WHERE f.precio_cup IS DISTINCT FROM COALESCE(pv.precio_venta_cup, 0)::numeric
            OR f.precio_usd IS DISTINCT FROM pv.precio_venta_usd::numeric
       ) t;

-- ── 7 · Stock: paridad exacta con fn_stock_saldos_presentacion (todas) ────
INSERT INTO _wapi_verif
SELECT 22,
       'stock = fn_stock_saldos_presentacion (cantidad, base, conocido, tiene_stock)',
       CASE WHEN count(*) = 0 THEN 'OK' ELSE 'FALLA' END,
       count(*)::text || ' discrepancias'
  FROM (
        SELECT f.id_producto
          FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0) f
          LEFT JOIN LATERAL (
              SELECT COALESCE(sum(x.saldo), 0)            AS saldo,
                     COALESCE(sum(x.equivalente_base), 0) AS base,
                     count(*)                             AS filas
                FROM public.fn_stock_saldos_presentacion(f.id_producto, NULL, NULL, true) x
          ) s ON TRUE
         WHERE f.cantidad      IS DISTINCT FROM s.saldo
            OR f.cantidad_base IS DISTINCT FROM s.base
            OR f.stock_conocido IS DISTINCT FROM (s.filas > 0)
            OR f.tiene_stock    IS DISTINCT FROM (s.base > 0)
       ) t;

-- ── 8 · stock_texto: no nulo con inventario, nulo si desconoce ────────────
-- La rama "Agotado" (conocido con base 0) no tiene casos naturales en newa; se
-- prueba con un fixture de stock forzado en probar_catalogo_tienda_rollback.sql.
-- Aquí se deja el invariante: ningún caso mal clasificado.
INSERT INTO _wapi_verif
SELECT 23,
       'stock_texto coherente (con stock -> texto; desconocido -> null)',
       CASE WHEN (SELECT count(*) FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0)
                  WHERE cantidad_base > 0 AND stock_texto IS NULL) = 0
                 AND (SELECT count(*) FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0)
                       WHERE NOT stock_conocido AND stock_texto IS NOT NULL) = 0
                 AND (SELECT count(*) FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0)
                       WHERE stock_conocido AND cantidad_base <= 0
                         AND stock_texto IS DISTINCT FROM 'Agotado') = 0
            THEN 'OK' ELSE 'FALLA' END,
       'con_stock_sin_texto=' || (SELECT count(*)::text FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0)
                                   WHERE cantidad_base > 0 AND stock_texto IS NULL)
       || ' desconocido_con_texto=' || (SELECT count(*)::text FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0)
                                         WHERE NOT stock_conocido AND stock_texto IS NOT NULL)
       || ' conocido_cero_mal=' || (SELECT count(*)::text FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0)
                                     WHERE stock_conocido AND cantidad_base <= 0
                                       AND stock_texto IS DISTINCT FROM 'Agotado')
       || ' desconocidos=' || (SELECT count(*)::text FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, false, false, 200, 0)
                                WHERE NOT stock_conocido);

-- ── 8b · solo_disponibles: ninguna fila devuelta sin stock ───────────────
-- El pre-filtro es EXISTS de la última fila por clave con `cantidad_final > 0`,
-- que es una APROXIMACIÓN: si los saldos de un producto se cancelan
-- (positivo + negativo) el equivalente en base puede quedar en 0 y la fila
-- saldría con `tiene_stock = false`. En newa no hay ningún caso así (medido:
-- 62 productos con stock real y 62 con pre-filtro). Si apareciera, esta fila
-- lo dice.
INSERT INTO _wapi_verif
SELECT 24,
       'solo_disponibles no devuelve filas sin stock (tienda 42)',
       CASE WHEN (SELECT count(*)
                    FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, true, false, 200, 0)
                   WHERE NOT tiene_stock) = 0
            THEN 'OK' ELSE 'FALLA' END,
       'filas=' || (SELECT count(*)::text
                      FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, true, false, 200, 0))
       || ' sin_stock=' || (SELECT count(*)::text
                              FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, true, false, 200, 0)
                             WHERE NOT tiene_stock)
       || ' total_count=' || COALESCE((SELECT max(total_count)::text
                                         FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL, true, false, 200, 0)), 'null');

-- ── 9 · Alcance (tienda 4: almacén 3 >= ubicación 3; almacén 5 >= ubic. 5) ─
INSERT INTO _wapi_verif
WITH c AS (
    SELECT
        (SELECT max(total_count) FROM public.fn_wapi_catalogo_tienda(4, NULL, NULL, NULL, NULL, NULL, true, false, 1, 0)) AS tienda,
        (SELECT max(total_count) FROM public.fn_wapi_catalogo_tienda(4, 3,    NULL, NULL, NULL, NULL, true, false, 1, 0)) AS alm3,
        (SELECT max(total_count) FROM public.fn_wapi_catalogo_tienda(4, 3,    3,    NULL, NULL, NULL, true, false, 1, 0)) AS ubi3,
        (SELECT max(total_count) FROM public.fn_wapi_catalogo_tienda(4, 5,    NULL, NULL, NULL, NULL, true, false, 1, 0)) AS alm5,
        (SELECT max(total_count) FROM public.fn_wapi_catalogo_tienda(4, 5,    5,    NULL, NULL, NULL, true, false, 1, 0)) AS ubi5
)
SELECT 30,
       'alcance tienda >= almacén >= ubicación (tienda 4, solo_disponibles)',
       CASE WHEN tienda >= alm3 AND alm3 >= ubi3 AND tienda >= alm5 AND alm5 >= ubi5
            THEN 'OK' ELSE 'FALLA' END,
       'tienda=' || COALESCE(tienda::text, 'null')
       || ' almacen3=' || COALESCE(alm3::text, 'null')
       || ' ubicacion3=' || COALESCE(ubi3::text, 'null')
       || ' almacen5=' || COALESCE(alm5::text, 'null')
       || ' ubicacion5=' || COALESCE(ubi5::text, 'null')
  FROM c;

-- ── 10 · alcance inválido → 22023 (un almacén de otra tienda) ─────────────
DO $$
DECLARE
    v_id_almacen bigint;
    v_estado     text;
BEGIN
    SELECT a.id INTO v_id_almacen
      FROM public.app_dat_almacen a
     WHERE a.id_tienda <> 42
       AND a.deleted_at IS NULL
     ORDER BY a.id
     LIMIT 1;

    IF v_id_almacen IS NULL THEN
        INSERT INTO _wapi_verif VALUES (31, 'alcance inválido -> 22023', 'FALLA',
                                        'no hay almacenes de otra tienda en newa');
        RETURN;
    END IF;

    BEGIN
        PERFORM public.fn_wapi_catalogo_tienda(42, v_id_almacen, NULL, NULL, NULL, NULL,
                                               false, false, 1, 0);
        INSERT INTO _wapi_verif VALUES (31, 'alcance inválido -> 22023', 'FALLA',
                                        'almacén ' || v_id_almacen || ' (de otra tienda) fue aceptado');
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_estado = RETURNED_SQLSTATE;
        INSERT INTO _wapi_verif VALUES (31, 'alcance inválido -> 22023',
                                        CASE WHEN v_estado = '22023' THEN 'OK' ELSE 'FALLA' END,
                                        'almacen=' || v_id_almacen || ' sqlstate=' || v_estado);
    END;
END $$;

-- ── 11 · Guard: usuario de OTRA tienda → 42501 (con rol authenticated) ────
DO $$
DECLARE
    v_uuid   uuid;
    v_denego boolean := false;
    v_estado text;
    v_error  text;
BEGIN
    SELECT d.uuid INTO v_uuid
      FROM public.app_dat_dueno d
     WHERE d.id_tienda <> 42
       AND NOT EXISTS (SELECT 1 FROM public.app_dat_dueno       x WHERE x.id_tienda = 42 AND x.uuid = d.uuid)
       AND NOT EXISTS (SELECT 1 FROM public.app_dat_gerente     x WHERE x.id_tienda = 42 AND x.uuid = d.uuid)
       AND NOT EXISTS (SELECT 1 FROM public.app_dat_supervisor  x WHERE x.id_tienda = 42 AND x.uuid = d.uuid)
       AND NOT EXISTS (SELECT 1 FROM public.auditor             x WHERE x.id_tienda = 42 AND x.uuid = d.uuid)
     ORDER BY d.id_tienda, d.uuid
     LIMIT 1;

    IF v_uuid IS NULL THEN
        INSERT INTO _wapi_verif VALUES (50, 'guard: usuario de otra tienda -> 42501', 'FALLA',
                                        'no hay usuario de otra tienda en newa');
        RETURN;
    END IF;

    BEGIN
        PERFORM set_config('request.jwt.claims',
                           json_build_object('sub', v_uuid, 'role', 'authenticated')::text,
                           true);
        EXECUTE 'SET LOCAL ROLE authenticated';

        BEGIN
            PERFORM count(*) FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL,
                                                                 NULL, false, false, 1, 0);
        EXCEPTION WHEN insufficient_privilege THEN
            v_denego := true;
        END;

        EXECUTE 'RESET ROLE';
        PERFORM set_config('request.jwt.claims', '', true);

        INSERT INTO _wapi_verif VALUES (50, 'guard: usuario de otra tienda -> 42501',
                                        CASE WHEN v_denego THEN 'OK' ELSE 'FALLA' END,
                                        'uuid=' || v_uuid::text
                                        || CASE WHEN v_denego THEN ' sqlstate=42501'
                                                ELSE ' la RPC no denegó' END);
    EXCEPTION WHEN OTHERS THEN
        EXECUTE 'RESET ROLE';
        GET STACKED DIAGNOSTICS v_estado = RETURNED_SQLSTATE, v_error = MESSAGE_TEXT;
        INSERT INTO _wapi_verif VALUES (50, 'guard: usuario de otra tienda -> 42501', 'FALLA',
                                        'sqlstate=' || v_estado || ' ' || v_error);
    END;
END $$;

-- ── 12 · Modo ids: orden del array, total_count = filas, sin filtros ──────
INSERT INTO _wapi_verif
WITH arr AS (
    SELECT ARRAY(SELECT p.id
                   FROM public.app_dat_producto p
                  WHERE p.id_tienda = 42
                    AND p.deleted_at IS NULL
                  ORDER BY p.denominacion DESC, p.id DESC
                  LIMIT 5) AS ids
), r AS (
    SELECT f.id_producto, f.total_count
      FROM arr
      CROSS JOIN LATERAL public.fn_wapi_catalogo_tienda(42, NULL, NULL, arr.ids, NULL, NULL,
                                                        false, false, 5, 0) f
)
SELECT 40,
       'modo ids: mismo orden que el array, total_count = filas',
       CASE WHEN (SELECT array_agg(id_producto) FROM r) = (SELECT ids FROM arr)
                 AND (SELECT max(total_count) FROM r) = (SELECT cardinality(ids) FROM arr)
            THEN 'OK' ELSE 'FALLA' END,
       'ids=' || (SELECT ids::text FROM arr)
       || ' devueltos=' || (SELECT array_agg(id_producto)::text FROM r)
       || ' total=' || COALESCE((SELECT max(total_count)::text FROM r), 'null');

-- ── 13 · Modo ids: un id de otra tienda se omite (no rompe ni se cuela) ───
INSERT INTO _wapi_verif
WITH x AS (
    SELECT (SELECT p.id FROM public.app_dat_producto p
             WHERE p.id_tienda = 42 AND p.deleted_at IS NULL ORDER BY p.id LIMIT 1) AS id42,
           (SELECT p.id FROM public.app_dat_producto p
             WHERE p.id_tienda =  4 AND p.deleted_at IS NULL ORDER BY p.id LIMIT 1) AS id4
), r AS (
    SELECT f.id_producto, f.total_count
      FROM x
      CROSS JOIN LATERAL public.fn_wapi_catalogo_tienda(42, NULL, NULL,
                                                        ARRAY[x.id42, x.id4], NULL, NULL,
                                                        false, false, 10, 0) f
)
SELECT 41,
       'modo ids: omite el id de otra tienda',
       CASE WHEN (SELECT count(*) FROM r) = 1
                 AND (SELECT max(id_producto) FROM r) = (SELECT id42 FROM x)
                 AND (SELECT max(total_count) FROM r) = 1
            THEN 'OK' ELSE 'FALLA' END,
       'id42=' || COALESCE((SELECT id42::text FROM x), 'null')
       || ' id4=' || COALESCE((SELECT id4::text FROM x), 'null')
       || ' filas=' || (SELECT count(*)::text FROM r);

-- ── 14 · Invariante del alcance tienda: 0 filas de inventario cruzadas ────
INSERT INTO _wapi_verif
SELECT 42,
       'invariante: inventario de un producto solo en almacenes de su tienda',
       CASE WHEN (SELECT count(*)
                    FROM public.app_dat_inventario_productos ip
                    JOIN public.app_dat_producto p       ON p.id  = ip.id_producto
                    JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
                    JOIN public.app_dat_almacen a         ON a.id  = la.id_almacen
                   WHERE p.id_tienda <> a.id_tienda) = 0
            THEN 'OK' ELSE 'FALLA' END,
       (SELECT count(*)::text
          FROM public.app_dat_inventario_productos ip
          JOIN public.app_dat_producto p       ON p.id  = ip.id_producto
          JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
          JOIN public.app_dat_almacen a         ON a.id  = la.id_almacen
         WHERE p.id_tienda <> a.id_tienda) || ' filas cruzadas';

-- ── RESUMEN ────────────────────────────────────────────────────────────────
INSERT INTO _wapi_verif
SELECT 999,
       'RESUMEN',
       CASE WHEN count(*) FILTER (WHERE resultado = 'FALLA') = 0 THEN 'OK' ELSE 'FALLA' END,
       count(*)::text || ' chequeos, '
       || count(*) FILTER (WHERE resultado = 'FALLA')::text || ' FALLA'
  FROM _wapi_verif;

SELECT orden, resultado, cheque, detalle
  FROM _wapi_verif
 ORDER BY orden;

ROLLBACK;
