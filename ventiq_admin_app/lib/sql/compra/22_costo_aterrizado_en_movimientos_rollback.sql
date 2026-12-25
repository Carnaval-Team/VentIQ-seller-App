-- Rollback de 22_costo_aterrizado_en_movimientos.sql.
-- Vuelve cada fuente a su valor de factura anterior. Idempotente: si ya no
-- está el parche, sale sin tocar nada.

BEGIN;

DO $$
DECLARE
    d text;
    n text;
BEGIN
    d := replace(
        pg_get_functiondef('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure),
        E'\r\n', E'\n');
    IF position('SUM(rp.cantidad * COALESCE(NULLIF(rp.costo_real' in d) = 0 THEN
        RETURN;
    END IF;
    n := regexp_replace(
        d,
        'COALESCE\(\(SELECT SUM\(rp\.cantidad \* COALESCE\(NULLIF\(rp\.costo_real, 0\), rp\.precio_unitario, 0\)\) FROM app_dat_recepcion_productos rp WHERE rp\.id_operacion = o\.id\), orec\.monto_total, 0\)::NUMERIC,',
        'COALESCE(orec.monto_total, 0)::NUMERIC,');
    IF n = d THEN
        RAISE EXCEPTION 'rollback 22: no se pudo revertir el total de recepcion';
    END IF;
    EXECUTE n;
END;
$$;

DO $$
DECLARE
    d text;
    n text;
    nuevo text := E'jsonb_build_object(\'valor_aterrizado\', COALESCE((SELECT sum(rp.cantidad * COALESCE(NULLIF(rp.costo_real, 0), rp.precio_unitario, 0)) FROM public.app_dat_recepcion_productos rp WHERE rp.id_operacion = r.id_operacion), 0), \'valor_recibido\', COALESCE(NULLIF(r.monto_valorizado, 0),';
    ancla text := E'jsonb_build_object(\'valor_recibido\', COALESCE(NULLIF(r.monto_valorizado, 0),';
BEGIN
    d := replace(
        pg_get_functiondef('public.fn_fdi_compra_detalle(bigint)'::regprocedure),
        E'\r\n', E'\n');
    IF position('valor_aterrizado' in d) = 0 THEN
        RETURN;
    END IF;
    n := replace(d, nuevo, ancla);
    IF n = d THEN
        RAISE EXCEPTION 'rollback 22: no se pudo quitar valor_aterrizado';
    END IF;
    EXECUTE n;
END;
$$;

DO $$
DECLARE
    d text;
    n text;
    ancla text := E'    COALESCE(t.ep_importe_real, t.rp_cantidad * t.rp_costo_real)::NUMERIC,\n';
    nuevo text := E'    t.ep_importe_real::NUMERIC,\n';
BEGIN
    d := replace(
        pg_get_functiondef('public.get_product_movements_v5(bigint,date,date,bigint,bigint,integer,integer)'::regprocedure),
        E'\r\n', E'\n');
    IF position('t.rp_cantidad * t.rp_costo_real' in d) = 0 THEN
        RETURN;
    END IF;
    n := replace(d, ancla, nuevo);
    IF n = d THEN
        RAISE EXCEPTION 'rollback 22: no se pudo revertir importe_real';
    END IF;
    EXECUTE n;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;
