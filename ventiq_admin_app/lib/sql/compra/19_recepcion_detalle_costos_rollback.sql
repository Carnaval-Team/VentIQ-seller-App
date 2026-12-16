-- ============================================================================
-- 19_recepcion_detalle_costos_rollback.sql — reversa de 19
--
-- Entorno: `newa`. Quita de `fn_listar_operaciones_inventario_new`:
--   · la clave `costos` de cada línea de recepción (las dos sangrías),
--   · la clave `compra` de `detalles`.
--
-- Reversa por anclas: si el parche no está, no hace nada (no falla). main
-- guarda los cuerpos con CRLF: se normaliza antes de anclar.
--
-- No revierte datos: las filas de `app_dat_recepcion_producto_costo` se quedan
-- (las escribe la recepción, no este script).
-- ============================================================================

BEGIN;

DO $$
DECLARE
    d text;
    n text;
    con_a text := E'                        ''precio_unitario'', rp.precio_unitario, ''costo_real'', rp.costo_real,\n                        ''costos'', COALESCE((\n                            SELECT jsonb_agg(jsonb_build_object(\n                                       ''denominacion'', COALESCE(t.denominacion, ''Costo #'' || c.id_tipo_costo),\n                                       ''monto_usd'', c.monto_usd,\n                                       ''monto_unitario'', CASE WHEN COALESCE(rp.cantidad, 0) > 0\n                                                                THEN round(c.monto_usd / rp.cantidad, 6)\n                                                                ELSE 0 END\n                                   ) ORDER BY c.id)\n                              FROM public.app_dat_recepcion_producto_costo c\n                              LEFT JOIN public.app_cont_tipo_costo t ON t.id = c.id_tipo_costo\n                             WHERE c.id_recepcion_producto = rp.id\n                               AND c.revertido_at IS NULL\n                        ), ''[]''::jsonb)\n';
    sin_a text := E'                        ''precio_unitario'', rp.precio_unitario, ''costo_real'', rp.costo_real\n';
    con_b text := E'                 ''precio_unitario'', rp.precio_unitario, ''costo_real'', rp.costo_real,\n                 ''costos'', COALESCE((\n                     SELECT jsonb_agg(jsonb_build_object(\n                                ''denominacion'', COALESCE(t.denominacion, ''Costo #'' || c.id_tipo_costo),\n                                ''monto_usd'', c.monto_usd,\n                                ''monto_unitario'', CASE WHEN COALESCE(rp.cantidad, 0) > 0\n                                                         THEN round(c.monto_usd / rp.cantidad, 6)\n                                                         ELSE 0 END\n                            ) ORDER BY c.id)\n                       FROM public.app_dat_recepcion_producto_costo c\n                       LEFT JOIN public.app_cont_tipo_costo t ON t.id = c.id_tipo_costo\n                      WHERE c.id_recepcion_producto = rp.id\n                        AND c.revertido_at IS NULL\n                 ), ''[]''::jsonb)\n';
    sin_b text := E'                 ''precio_unitario'', rp.precio_unitario, ''costo_real'', rp.costo_real\n';
    con_det text := E'            ''items'', COALESCE(ops.det_items, ''[]''::jsonb),\n            ''compra'', (\n                SELECT jsonb_build_object(''id_compra'', cr.id_compra, ''numero_compra'', cc.numero_compra)\n                  FROM public.fdi_dat_compra_recepcion cr\n                  JOIN public.fdi_dat_compra cc ON cc.id = cr.id_compra\n                 WHERE cr.id_operacion = ops.op_id\n                 LIMIT 1)\n        )::JSONB,';
    sin_det text := E'            ''items'', COALESCE(ops.det_items, ''[]''::jsonb)\n        )::JSONB,';
BEGIN
    d := replace(pg_get_functiondef('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('''monto_unitario''' in n) = 0 THEN
        RETURN; -- no hay parche que revertir
    END IF;

    n := replace(n, con_a, sin_a);
    n := replace(n, con_b, sin_b);
    n := replace(n, con_det, sin_det);

    IF n = d THEN
        RAISE EXCEPTION 'rollback 19: el parche está pero no se revirtió ninguna ancla';
    END IF;

    EXECUTE n;
END;
$$;

DO $$
DECLARE v text;
BEGIN
    v := pg_get_functiondef('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure);
    IF position('''monto_unitario''' in v) > 0 THEN
        RAISE EXCEPTION 'rollback 19: quedó monto_unitario en la función';
    END IF;
END;
$$;

COMMIT;
