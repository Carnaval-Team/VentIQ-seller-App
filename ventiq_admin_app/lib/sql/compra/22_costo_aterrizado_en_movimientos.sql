-- ============================================================================
-- 22_costo_aterrizado_en_movimientos.sql
--
-- El importe de una recepción para inventario es su costo aterrizado
-- (`app_dat_recepcion_productos.costo_real` × cantidad), no la factura del
-- proveedor. Este script alinea las tres fuentes que aún enseñaban factura:
--
--   1. `fn_listar_operaciones_inventario_new`: `total` de las recepciones.
--   2. `fn_fdi_compra_detalle`: agrega `valor_aterrizado` a cada recepción.
--   3. `get_product_movements_v5`: `importe_real` de una recepción.
--
-- Portabilidad: normaliza CRLF→LF y busca anclas que existen igual en newa y
-- main; no reemplaza cuerpos completos. Idempotente: si el parche ya está,
-- sale sin tocar nada. Rollback: 22_..._rollback.sql.
-- ============================================================================

BEGIN;

DO $$
BEGIN
    IF to_regprocedure('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)') IS NULL THEN
        RAISE EXCEPTION '22: falta fn_listar_operaciones_inventario_new';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_detalle(bigint)') IS NULL THEN
        RAISE EXCEPTION '22: falta fn_fdi_compra_detalle';
    END IF;
    IF to_regprocedure('public.get_product_movements_v5(bigint,date,date,bigint,bigint,integer,integer)') IS NULL THEN
        RAISE EXCEPTION '22: falta get_product_movements_v5';
    END IF;
    IF to_regclass('public.app_dat_recepcion_productos') IS NULL THEN
        RAISE EXCEPTION '22: falta app_dat_recepcion_productos';
    END IF;
END;
$$;

-- 1) Movimientos de inventario: el total de la operación de recepción.
DO $$
DECLARE
    d text;
    n text;
BEGIN
    d := replace(
        pg_get_functiondef('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure),
        E'\r\n', E'\n');

    IF position('SUM(rp.cantidad * COALESCE(NULLIF(rp.costo_real' in d) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    n := regexp_replace(
        d,
        'COALESCE\(orec\.monto_total, 0\)::NUMERIC,',
        'COALESCE((SELECT SUM(rp.cantidad * COALESCE(NULLIF(rp.costo_real, 0), rp.precio_unitario, 0)) FROM app_dat_recepcion_productos rp WHERE rp.id_operacion = o.id), orec.monto_total, 0)::NUMERIC,');
    IF n = d THEN
        RAISE EXCEPTION '22: no se encontro el total de recepcion en fn_listar_operaciones_inventario_new';
    END IF;
    EXECUTE n;
END;
$$;

-- 2) Detalle de compra: valor aterrizado de cada recepción.
DO $$
DECLARE
    d text;
    n text;
    ancla text := E'jsonb_build_object(\'valor_recibido\', COALESCE(NULLIF(r.monto_valorizado, 0),';
    nuevo text := E'jsonb_build_object(\'valor_aterrizado\', COALESCE((SELECT sum(rp.cantidad * COALESCE(NULLIF(rp.costo_real, 0), rp.precio_unitario, 0)) FROM public.app_dat_recepcion_productos rp WHERE rp.id_operacion = r.id_operacion), 0), \'valor_recibido\', COALESCE(NULLIF(r.monto_valorizado, 0),';
BEGIN
    d := replace(
        pg_get_functiondef('public.fn_fdi_compra_detalle(bigint)'::regprocedure),
        E'\r\n', E'\n');

    IF position('valor_aterrizado' in d) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    n := replace(d, ancla, nuevo);
    IF n = d THEN
        RAISE EXCEPTION '22: no se encontro el ancla de recepciones en fn_fdi_compra_detalle';
    END IF;
    EXECUTE n;
END;
$$;

-- 3) Kardex del producto: importe real de la recepción = costo_real × cantidad.
DO $$
DECLARE
    d text;
    n text;
    ancla text := E'    t.ep_importe_real::NUMERIC,\n';
    nuevo text := E'    COALESCE(t.ep_importe_real, t.rp_cantidad * t.rp_costo_real)::NUMERIC,\n';
BEGIN
    d := replace(
        pg_get_functiondef('public.get_product_movements_v5(bigint,date,date,bigint,bigint,integer,integer)'::regprocedure),
        E'\r\n', E'\n');

    IF position('t.rp_cantidad * t.rp_costo_real' in d) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    n := replace(d, ancla, nuevo);
    IF n = d THEN
        RAISE EXCEPTION '22: no se encontro el importe_real en get_product_movements_v5';
    END IF;
    EXECUTE n;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;

-- Verificación de solo lectura sugerida (newa, con la recepción 62 / op 441):
--   select total from fn_listar_operaciones_inventario_new(p_id_tienda:=44, p_limite:=100)
--    where id = 441;                          -- 44950 (no 39950)
--   select r->>'valor_aterrizado'
--     from jsonb_array_elements(fn_fdi_compra_detalle(134)->'recepciones') r; -- 44950
--   select costo_real, importe_real from get_product_movements_v5(167, null, null, null, null, 0, 20)
--    where id_operacion = 441;                -- 1.9127... y 44950
