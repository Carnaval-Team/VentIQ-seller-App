-- ============================================================================
--  Prueba con fixtures y ROLLBACK · fn_wapi_catalogo_tienda (fase 1)
--  Fecha: 2026-12-14
--  Plan: docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md
--
--  En newa `app_mkt_tipo_promocion` y `app_mkt_promociones` están VACÍAS, así
--  que la resolución de promociones no se puede dar por buena sin fixtures.
--  Este archivo los crea, comprueba el resultado de la RPC y termina en
--  ROLLBACK: no queda nada en la base.
--
--  Fixtures:
--    A · FX-PCT   porcentaje 10% ligada al producto    (incondicional)
--    B · FX-GLB   monto 25 con `aplica_todo`           (incondicional)
--    C · FX-COND  porcentaje 20% con `min_compra = 3`  (condicionada)
--    D · FX-OTRA  porcentaje 50% de OTRA TIENDA, ligada al mismo producto que
--                 A para probar que el filtro por tienda es el que la descarta.
--    E · stock forzado a 0 de un producto con inventario → `stock_texto` debe
--        decir "Agotado" (en newa no hay ningún producto conocnido a 0 de
--        forma natural, así que la rama se prueba aquí).
--
--  La última consulta lista los chequeos. Si alguna fila sale 'FALLA', la RPC
--  está mal: corregir y repetir. El ROLLBACK final deshace todo.
-- ============================================================================

BEGIN;

CREATE TEMP TABLE _fx (
    id_pct     bigint,
    id_glob    bigint,
    id_cond    bigint,
    id_agotado bigint
) ON COMMIT DROP;

-- Productos de la tienda 42 usados como caso:
--   28 = "Base Líquida FIT" (900 CUP), 30 = "Esponja rectangular" (150 CUP),
--   32 = "Cápsulas Capilares" (90 CUP), 151 = "Serum Axiu" (1 unidad en stock).
INSERT INTO _fx
SELECT (SELECT id FROM public.app_dat_producto WHERE id = 28  AND id_tienda = 42),
       (SELECT id FROM public.app_dat_producto WHERE id = 30  AND id_tienda = 42),
       (SELECT id FROM public.app_dat_producto WHERE id = 32  AND id_tienda = 42),
       (SELECT id FROM public.app_dat_producto WHERE id = 151 AND id_tienda = 42);

CREATE TEMP TABLE _fx_res (
    orden     integer,
    cheque    text,
    resultado text,
    detalle   text
) ON COMMIT DROP;

-- ── Fixtures de promoción ─────────────────────────────────────────────────
INSERT INTO public.app_mkt_tipo_promocion (id, denominacion, descripcion, created_at)
VALUES (1, 'Descuento porcentual', 'fixture wapi catalogo', now()),
       (2, 'Descuento exacto',     'fixture wapi catalogo', now())
ON CONFLICT (id) DO NOTHING;

-- A · porcentaje por producto (tienda 42)
WITH nueva AS (
    INSERT INTO public.app_mkt_promociones
        (id_tienda, id_tipo_promocion, codigo_promocion, nombre, descripcion,
         valor_descuento, fecha_inicio, fecha_fin, min_compra, limite_usos,
         aplica_todo, estado, requiere_medio_pago, id_medio_pago_requerido, created_at)
    VALUES (42, 1, 'FX-PCT', 'FIXTURE PCT', 'fixture wapi',
            10, now() - interval '1 hour', NULL, NULL, NULL,
            false, true, false, NULL, now())
    RETURNING id
)
INSERT INTO public.app_mkt_promocion_productos (id_promocion, id_producto)
SELECT nueva.id, (SELECT id_pct FROM _fx) FROM nueva;

-- B · global (aplica_todo) de tienda 42
INSERT INTO public.app_mkt_promociones
    (id_tienda, id_tipo_promocion, codigo_promocion, nombre, descripcion,
     valor_descuento, fecha_inicio, fecha_fin, min_compra, limite_usos,
     aplica_todo, estado, requiere_medio_pago, id_medio_pago_requerido, created_at)
VALUES (42, 2, 'FX-GLB', 'FIXTURE GLOBAL', 'fixture wapi',
        25, now() - interval '1 hour', NULL, NULL, NULL,
        true, true, false, NULL, now());

-- C · condicionada por min_compra (producto de tienda 42)
WITH nueva AS (
    INSERT INTO public.app_mkt_promociones
        (id_tienda, id_tipo_promocion, codigo_promocion, nombre, descripcion,
         valor_descuento, fecha_inicio, fecha_fin, min_compra, limite_usos,
         aplica_todo, estado, requiere_medio_pago, id_medio_pago_requerido, created_at)
    VALUES (42, 1, 'FX-COND', 'FIXTURE COND', 'fixture wapi',
            20, now() - interval '1 hour', NULL, 3, NULL,
            false, true, false, NULL, now())
    RETURNING id
)
INSERT INTO public.app_mkt_promocion_productos (id_promocion, id_producto)
SELECT nueva.id, (SELECT id_cond FROM _fx) FROM nueva;

-- D · promoción de OTRA TIENDA (4) ligada al mismo producto que A: si el
--     filtro por tienda fallara, ganaría esta por prioridad/fecha/id.
WITH nueva AS (
    INSERT INTO public.app_mkt_promociones
        (id_tienda, id_tipo_promocion, codigo_promocion, nombre, descripcion,
         valor_descuento, fecha_inicio, fecha_fin, min_compra, limite_usos,
         aplica_todo, estado, requiere_medio_pago, id_medio_pago_requerido, created_at)
    VALUES (4, 1, 'FX-OTRA', 'FIXTURE OTRA TIENDA', 'fixture wapi',
            50, now() - interval '1 hour', NULL, NULL, NULL,
            false, true, false, NULL, now())
    RETURNING id
)
INSERT INTO public.app_mkt_promocion_productos (id_promocion, id_producto)
SELECT nueva.id, (SELECT id_pct FROM _fx) FROM nueva;

-- ── 1 · promo % por producto (incondicional) ──────────────────────────────
INSERT INTO _fx_res
SELECT 1, 'promo % por producto -> porcentaje, 810, incondicional',
       CASE WHEN f.promo_codigo = 'FX-PCT'
                 AND f.promo_tipo = 'porcentaje'
                 AND f.promo_precio_cup = 810
                 AND f.promo_incondicional
            THEN 'OK' ELSE 'FALLA' END,
       format('codigo=%s tipo=%s precio=%s antes=%s min_compra=%s incondicional=%s',
              f.promo_codigo, f.promo_tipo, f.promo_precio_cup, f.precio_cup,
              f.promo_min_compra, f.promo_incondicional)
  FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL,
                                      ARRAY[(SELECT id_pct FROM _fx)], NULL, NULL,
                                      false, false, 10, 0) f;

-- ── 2 · promo global aplica_todo (a un producto sin promo propia) ─────────
INSERT INTO _fx_res
SELECT 2, 'promo global aplica_todo -> monto, incondicional',
       CASE WHEN f.promo_codigo = 'FX-GLB'
                 AND f.promo_tipo = 'monto'
                 AND f.promo_precio_cup = 24975
                 AND f.promo_incondicional
            THEN 'OK' ELSE 'FALLA' END,
       format('codigo=%s tipo=%s precio=%s antes=%s incondicional=%s',
              f.promo_codigo, f.promo_tipo, f.promo_precio_cup, f.precio_cup,
              f.promo_incondicional)
  FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, ARRAY[53::bigint], NULL, NULL,
                                      false, false, 10, 0) f;

-- ── 3 · promo condicionada min_compra=3 → etiqueta, NO se aplica el precio ─
-- La RPC sí calcula `promo_precio_*` para cualquier descuento (contrato §7);
-- el que decide si se usa como precio es `promo_incondicional`, que aquí es
-- false. El mensaje (fase 2) solo cambia el precio si es incondicional.
INSERT INTO _fx_res
SELECT 3, 'promo condicionada (min_compra=3) -> calcula precio pero no incondicional',
       CASE WHEN f.promo_codigo = 'FX-COND'
                 AND f.promo_tipo = 'porcentaje'
                 AND f.promo_min_compra = 3
                 AND f.promo_precio_cup = 72
                 AND NOT f.promo_incondicional
            THEN 'OK' ELSE 'FALLA' END,
       format('codigo=%s tipo=%s min_compra=%s precio_promo=%s incondicional=%s',
              f.promo_codigo, f.promo_tipo, f.promo_min_compra,
              f.promo_precio_cup, f.promo_incondicional)
  FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL,
                                      ARRAY[(SELECT id_cond FROM _fx)], NULL, NULL,
                                      false, false, 10, 0) f;

-- ── 4 · la promo de otra tienda no aparece en el catálogo de la 42 ───────
INSERT INTO _fx_res
SELECT 4, 'promo de otra tienda no aparece',
       CASE WHEN count(*) FILTER (WHERE f.promo_codigo = 'FX-OTRA') = 0
                 AND (SELECT x3.promo_codigo FROM
                          public.fn_wapi_catalogo_tienda(42, NULL, NULL,
                              ARRAY[(SELECT id_pct FROM _fx)], NULL, NULL,
                              false, false, 10, 0) x3) = 'FX-PCT'
            THEN 'OK' ELSE 'FALLA' END,
       count(*)::text || ' filas de tienda 42; con FX-OTRA='
       || count(*) FILTER (WHERE f.promo_codigo = 'FX-OTRA')::text
  FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, NULL, NULL,
                                      false, false, 200, 0) f;

-- ── 5 · "Agotado" cuando hay inventario conocido en 0 ────────────────────
-- El trigger de agotado no aporta nada en un rollback y sí ensucia: se apaga
-- solo para esta transacción.
SET LOCAL session_replication_role = replica;

UPDATE public.app_dat_inventario_productos
   SET cantidad_final = 0
 WHERE id_producto = (SELECT id_agotado FROM _fx)
   AND id_tienda   = 42;

SET LOCAL session_replication_role = origin;

INSERT INTO _fx_res
SELECT 5, 'stock conocido a 0 -> stock_texto Agotado y tiene_stock false',
       CASE WHEN f.stock_conocido
                 AND f.cantidad_base = 0
                 AND f.stock_texto = 'Agotado'
                 AND NOT f.tiene_stock
            THEN 'OK' ELSE 'FALLA' END,
       format('conocido=%s base=%s texto=%s tiene_stock=%s',
              f.stock_conocido, f.cantidad_base, f.stock_texto, f.tiene_stock)
  FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL,
                                      ARRAY[(SELECT id_agotado FROM _fx)], NULL, NULL,
                                      false, false, 10, 0) f;

-- ── 6 · ids duplicados en el array no duplican filas ─────────────────────
INSERT INTO _fx_res
SELECT 6, 'ids duplicados no duplican filas',
       CASE WHEN count(*) = 1 AND max(total_count) = 1 THEN 'OK' ELSE 'FALLA' END,
       'filas=' || count(*)::text || ' total=' || COALESCE(max(total_count)::text, 'null')
  FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL,
                                      ARRAY[(SELECT id_glob FROM _fx),
                                            (SELECT id_glob FROM _fx)], NULL, NULL,
                                      true, true, 10, 0) f;

-- ── 7 · filtros del modo listado (búsqueda unaccent y categoría) ─────────
INSERT INTO _fx_res
SELECT 7, 'búsqueda + categoría + solo_con_imagen no rompen ni inventan filas',
       CASE WHEN (SELECT count(*)
                    FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL,
                                                        'liquida', NULL,
                                                        false, false, 200, 0)) > 0
                 AND (SELECT count(*)
                        FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, 'liquida',
                                                            (SELECT id_categoria
                                                               FROM public.app_dat_producto
                                                              WHERE id = (SELECT id_pct FROM _fx)),
                                                            false, true, 200, 0)) > 0
                 AND (SELECT count(*)
                        FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL,
                                                            'zzzz-no-existe', NULL,
                                                            false, false, 200, 0)) = 0
            THEN 'OK' ELSE 'FALLA' END,
       'liquida=' || (SELECT count(*)::text FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, 'liquida', NULL, false, false, 200, 0))
       || ' liquida+cat+imagen=' || (SELECT count(*)::text FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, 'liquida',
              (SELECT id_categoria FROM public.app_dat_producto WHERE id = (SELECT id_pct FROM _fx)),
              false, true, 200, 0))
       || ' inexistente=' || (SELECT count(*)::text FROM public.fn_wapi_catalogo_tienda(42, NULL, NULL, NULL, 'zzzz-no-existe', NULL, false, false, 200, 0));

-- ── RESUMEN ───────────────────────────────────────────────────────────────
INSERT INTO _fx_res
SELECT 99, 'RESUMEN',
       CASE WHEN count(*) FILTER (WHERE resultado = 'FALLA') = 0 THEN 'OK' ELSE 'FALLA' END,
       count(*)::text || ' chequeos, '
       || count(*) FILTER (WHERE resultado = 'FALLA')::text || ' FALLA'
  FROM _fx_res;

SELECT orden, resultado, cheque, detalle
  FROM _fx_res
 ORDER BY orden;

ROLLBACK;
