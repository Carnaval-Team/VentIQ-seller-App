-- ============================================================================
-- 18_costo_real_en_recepcion_rollback.sql — reversa de 18
--
-- Entorno: `newa`. Deshace SOLO lo que agregó `18_costo_real_en_recepcion.sql`:
--   · dropea el helper `fn_fdi_recepcion_actualizar_costo_real`;
--   · devuelve `fn_fdi_compra_repartir_aterrizaje` a su cuerpo de 13b (sin
--     guarda de "nada que repartir", con el DELETE original y sin escribir
--     `costo_real`);
--   · quita el `PERFORM` de `fn_fdi_recepcion_con_costos`;
--   · quita el aterrizaje y el campo `aterrizaje` del vínculo;
--   · devuelve `fn_fdi_compra_costo_resumen` a leer el cargo del vínculo.
--
-- Es una reversa por anclas: si una ancla no aparece, ABORTA. Nunca deja una
-- función a medio revertir.
--
-- No revierte datos: `costo_real` que ya esté escrito se queda (es el valor
-- correcto y lo vuelve a calcular el completar).
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 1) repartir_aterrizaje
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
BEGIN
    -- main guarda los cuerpos con CRLF, newa con LF: se normaliza antes de anclar.
    d := replace(pg_get_functiondef('public.fn_fdi_compra_repartir_aterrizaje(bigint,numeric)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('omitido_por_vacio' in n) = 0 THEN
        RETURN; -- no hay parche que revertir
    END IF;

    -- (e) quitar la escritura de costo_real
    n := replace(n, E'    PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);\n\n    RETURN jsonb_build_object(', E'    RETURN jsonb_build_object(');

    -- (c+d) quitar la guarda y devolver el DELETE original
    n := replace(n, E'    -- Nada que repartir: no se toca NINGUNA fila. Antes este caso borraba los\n    -- costos que la recepcion habia capturado por linea y el adicional se\n    -- perdia (medido: compra 113, el 2,20 volvia a 2,00 al reaterrizar).\n    IF v_cargo_usd = 0 AND NOT EXISTS (\n           SELECT 1 FROM public.fdi_dat_compra_ajuste a\n            WHERE a.id_compra = v_link.id_compra\n              AND a.afecta_inventario IS TRUE\n              AND a.monto_capitalizado > 0\n              AND a.id_tipo_costo IS NOT NULL) THEN\n        PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);\n        RETURN jsonb_build_object(''status'',''sin_cargo'',''capitaliza'',false,\n            ''id_compra_recepcion'',p_id_compra_recepcion,\n            ''id_compra'',v_link.id_compra,''id_operacion'',v_link.id_operacion,\n            ''origen_pago'',v_link.origen_pago,''tasa_usd'',v_tasa,\n            ''monto_importadora'',v_link.monto_importadora,\n            ''cargo_usd'',0,''ajustes_aplicados'',0,''omitido_por_vacio'',true);\n    END IF;\n\n    DELETE FROM public.app_dat_recepcion_producto_costo c', E'    DELETE FROM public.app_dat_recepcion_producto_costo c');

    n := replace(n, E'       AND c.revertido_at IS NULL\n       AND (c.id_ajuste IS NOT NULL OR (v_cargo_usd > 0 AND c.id_tipo_costo = v_id_tipo));', E'       AND c.revertido_at IS NULL;');

    -- (b) devolver la exigencia del concepto Importadora
    n := replace(n, E'\n\n    IF v_cargo_usd > 0 AND v_id_tipo IS NULL THEN\n        RAISE EXCEPTION ''13b: no hay tipo de costo Importadora (ni de la tienda % ni global).'', v_link.id_tienda\n            USING ERRCODE = ''P0002'';\n    END IF;', E'');
    n := replace(n, E'    -- El concepto Importadora solo se exige si de verdad hay cargo (abajo).\n', E'    IF v_id_tipo IS NULL THEN\n        RAISE EXCEPTION ''13b: no hay tipo de costo Importadora (ni de la tienda % ni global).'', v_link.id_tienda\n            USING ERRCODE = ''P0002'';\n    END IF;\n\n');

    -- (a) devolver la validación de origen_pago
    n := replace(n, E'    IF COALESCE(v_link.monto_importadora, 0) > 0\n       AND v_link.origen_pago NOT IN (''wallet_importadora'', ''externo'') THEN', E'    IF v_link.origen_pago NOT IN (''wallet_importadora'', ''externo'') THEN');

    IF n = d THEN
        RAISE EXCEPTION 'rollback 18: no se revirtió fn_fdi_compra_repartir_aterrizaje';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2) fn_fdi_recepcion_con_costos
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_recepcion_con_costos(jsonb,jsonb,jsonb,uuid)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('fn_fdi_recepcion_actualizar_costo_real(v_operacion)' in n) = 0 THEN
        RETURN; -- no hay parche que revertir
    END IF;

    n := replace(n, E'    -- El costo aterrizado existe ya en el alta, no solo al completar.\n    PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_operacion);\n\n    RETURN jsonb_build_object(', E'    RETURN jsonb_build_object(');

    IF n = d THEN
        RAISE EXCEPTION 'rollback 18: no se revirtió fn_fdi_recepcion_con_costos';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 3) fn_fdi_compra_vincular_recepcion
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('v_aterrizaje jsonb;' in n) = 0 THEN
        RETURN; -- no hay parche que revertir
    END IF;

    n := replace(n, E'    -- El adicional de la compra se reparte AQUI, no en una segunda RPC del\n    -- cliente que podia fallar o llegar despues de completar. Un fallo no\n    -- deshace el vinculo, pero viaja en la respuesta: nunca en silencio.\n    BEGIN\n        v_aterrizaje := public.fn_fdi_compra_repartir_aterrizaje(v_link);\n    EXCEPTION WHEN OTHERS THEN\n        v_aterrizaje := jsonb_build_object(''status'', ''error'', ''message'', SQLERRM, ''sqlstate'', SQLSTATE, ''id_compra_recepcion'', v_link);\n    END;\n\n    RETURN jsonb_build_object(''status'',''ok'',''aterrizaje'',v_aterrizaje,''id_compra'',p_id_compra,', E'    RETURN jsonb_build_object(''status'',''ok'',''id_compra'',p_id_compra,');
    n := replace(n, E'    v_nuevo text; v_pct numeric := COALESCE(p_pct_importadora, 0);\n    v_aterrizaje jsonb;', E'    v_nuevo text; v_pct numeric := COALESCE(p_pct_importadora, 0);');

    IF n = d THEN
        RAISE EXCEPTION 'rollback 18: no se revirtió fn_fdi_compra_vincular_recepcion';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 4) fn_fdi_compra_costo_resumen
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_costo_resumen(bigint)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('INTO v_cargo' in n) = 0 THEN
        RETURN; -- no hay parche que revertir
    END IF;

    n := replace(n, E'    -- Cargo de importadora real: lo capitalizado por concepto. El\n    -- monto_importadora del vinculo puede quedar en 0 cuando el cargo entro\n    -- como costo adicional de la recepcion, y entonces el total aterrizado de\n    -- la compra no lo contaba nadie.\n    SELECT COALESCE(sum(c.monto_usd), 0) INTO v_cargo\n      FROM public.app_dat_recepcion_producto_costo c\n      JOIN public.fdi_dat_compra_recepcion r ON r.id = c.id_compra_recepcion\n     WHERE r.id_compra = p_id_compra\n       AND c.id_ajuste IS NULL\n       AND c.revertido_at IS NULL;\n\n    IF v_cargo = 0 THEN\n        SELECT COALESCE(sum(r.monto_importadora), 0) INTO v_cargo\n          FROM public.fdi_dat_compra_recepcion r\n         WHERE r.id_compra = p_id_compra;\n    END IF;\n\n    SELECT max(a.valor) INTO v_pct_decl', E'    SELECT max(a.valor) INTO v_pct_decl');
    -- El ancla del forward era única; la inversa necesita el vecino para no
    -- confundirse con cualquier otro `0,` del SELECT.
    n := replace(n, E'           0,\n           COALESCE(sum(r.monto_bruto_importadora), 0),', E'           COALESCE(sum(r.monto_importadora), 0),\n           COALESCE(sum(r.monto_bruto_importadora), 0),');

    IF n = d THEN
        RAISE EXCEPTION 'rollback 18: no se revirtió fn_fdi_compra_costo_resumen';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5) Helper
-- ---------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.fn_fdi_recepcion_actualizar_costo_real(bigint);

NOTIFY pgrst, 'reload schema';

COMMIT;
