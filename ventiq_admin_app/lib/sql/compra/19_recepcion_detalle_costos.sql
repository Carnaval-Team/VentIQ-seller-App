-- ============================================================================
-- 19_recepcion_detalle_costos.sql — el detalle de una recepción explica su
-- costo final: compra vinculada y costos adicionales cobrados por línea
--
-- Entorno: aplicado en `newa` (2026-12-16). Portable e idempotente: normaliza
-- CRLF/LF (main guarda los cuerpos con CRLF) y salta si ya está.
-- Producción NO se toca por MCP: se entrega como script del pase.
--
-- Problema: la operación de recepción muestra «Costo final: $2,20» sin decir
-- de dónde sale. El admin no puede saber si el extra es importadora, flete o
-- aduana, ni de qué compra viene.
--
-- Qué hace sobre `fn_listar_operaciones_inventario_new`:
--   1. En cada línea de recepción añade `costos`:
--      `[{denominacion, monto_usd, monto_unitario} ...]`, solo filas no
--      revertidas. `monto_usd` es el importe TOTAL de la línea (D1) y
--      `monto_unitario` = monto_usd / cantidad de la línea.
--   2. En `detalles` añade `compra` = `{id_compra, numero_compra}` cuando la
--      recepción está vinculada (`fdi_dat_compra_recepcion`).
--
-- ROLLBACK: 19_recepcion_detalle_costos_rollback.sql
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 0) Preflight
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v_falta text := '';
BEGIN
    IF to_regclass('public.app_dat_recepcion_producto_costo') IS NULL THEN
        v_falta := v_falta || ' app_dat_recepcion_producto_costo;';
    END IF;
    IF to_regclass('public.app_cont_tipo_costo') IS NULL THEN
        v_falta := v_falta || ' app_cont_tipo_costo;';
    END IF;
    IF to_regclass('public.fdi_dat_compra_recepcion') IS NULL THEN
        v_falta := v_falta || ' fdi_dat_compra_recepcion;';
    END IF;

    IF v_falta <> '' THEN
        RAISE EXCEPTION '19: faltan tablas:%.', v_falta USING ERRCODE = '42P01';
    END IF;

    IF to_regprocedure('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)') IS NULL THEN
        RAISE EXCEPTION '19: falta fn_listar_operaciones_inventario_new. Aplique 17.'
            USING ERRCODE = 'P0002';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- 1) Costos por línea + compra del vínculo
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    -- Los dos bloques de recepción vienen con sangrías distintas (24 y 17
    -- espacios); se parchean los dos explícitamente.
    ancla_a text := E'                        ''precio_unitario'', rp.precio_unitario, ''costo_real'', rp.costo_real\n';
    ancla_b text := E'                 ''precio_unitario'', rp.precio_unitario, ''costo_real'', rp.costo_real\n';
    costos_a text := E'                        ''precio_unitario'', rp.precio_unitario, ''costo_real'', rp.costo_real,\n                        ''costos'', COALESCE((\n                            SELECT jsonb_agg(jsonb_build_object(\n                                       ''denominacion'', COALESCE(t.denominacion, ''Costo #'' || c.id_tipo_costo),\n                                       ''monto_usd'', c.monto_usd,\n                                       ''monto_unitario'', CASE WHEN COALESCE(rp.cantidad, 0) > 0\n                                                                THEN round(c.monto_usd / rp.cantidad, 6)\n                                                                ELSE 0 END\n                                   ) ORDER BY c.id)\n                              FROM public.app_dat_recepcion_producto_costo c\n                              LEFT JOIN public.app_cont_tipo_costo t ON t.id = c.id_tipo_costo\n                             WHERE c.id_recepcion_producto = rp.id\n                               AND c.revertido_at IS NULL\n                        ), ''[]''::jsonb)\n';
    costos_b text := E'                 ''precio_unitario'', rp.precio_unitario, ''costo_real'', rp.costo_real,\n                 ''costos'', COALESCE((\n                     SELECT jsonb_agg(jsonb_build_object(\n                                ''denominacion'', COALESCE(t.denominacion, ''Costo #'' || c.id_tipo_costo),\n                                ''monto_usd'', c.monto_usd,\n                                ''monto_unitario'', CASE WHEN COALESCE(rp.cantidad, 0) > 0\n                                                         THEN round(c.monto_usd / rp.cantidad, 6)\n                                                         ELSE 0 END\n                            ) ORDER BY c.id)\n                       FROM public.app_dat_recepcion_producto_costo c\n                       LEFT JOIN public.app_cont_tipo_costo t ON t.id = c.id_tipo_costo\n                      WHERE c.id_recepcion_producto = rp.id\n                        AND c.revertido_at IS NULL\n                 ), ''[]''::jsonb)\n';
    ancla_det text := E'            ''items'', COALESCE(ops.det_items, ''[]''::jsonb)\n        )::JSONB,';
    nuevo_det text := E'            ''items'', COALESCE(ops.det_items, ''[]''::jsonb),\n            ''compra'', (\n                SELECT jsonb_build_object(''id_compra'', cr.id_compra, ''numero_compra'', cc.numero_compra)\n                  FROM public.fdi_dat_compra_recepcion cr\n                  JOIN public.fdi_dat_compra cc ON cc.id = cr.id_compra\n                 WHERE cr.id_operacion = ops.op_id\n                 LIMIT 1)\n        )::JSONB,';
BEGIN
    d := replace(pg_get_functiondef('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('''monto_unitario''' in n) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    IF position(ancla_a in n) = 0 OR position(ancla_b in n) = 0 THEN
        RAISE EXCEPTION '19: no se encontraron los dos bloques de línea de recepción';
    END IF;
    n := replace(n, ancla_a, costos_a);
    n := replace(n, ancla_b, costos_b);

    IF position(ancla_det in n) = 0 THEN
        RAISE EXCEPTION '19: ancla del objeto detalles no encontrada';
    END IF;
    n := replace(n, ancla_det, nuevo_det);

    IF n = d THEN
        RAISE EXCEPTION '19: no se aplicó ningún cambio a fn_listar_operaciones_inventario_new';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2) Postflight
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v text;
BEGIN
    v := pg_get_functiondef('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure);

    IF (length(v) - length(replace(v, '''monto_unitario''', ''))) / length('''monto_unitario''') <> 2 THEN
        RAISE EXCEPTION '19: se esperaban 2 bloques con monto_unitario';
    END IF;
    IF position('''compra'', (' in v) = 0 THEN
        RAISE EXCEPTION '19: falta el bloque compra en detalles';
    END IF;
    IF position('AND c.revertido_at IS NULL' in v) = 0 THEN
        RAISE EXCEPTION '19: los costos no excluyen las filas revertidas';
    END IF;
END;
$$;

COMMIT;
