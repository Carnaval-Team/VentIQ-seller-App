-- ============================================================================
-- 10_liquidacion_sin_merma.sql
--
-- Las liquidaciones solo manejan ventas. Las mermas se gestionan fuera
-- (detalle de isotanque / registrar merma) y no deben devolver capital ni
-- restar ganancia dentro de preview/crear liquidación combustible.
--
-- Idempotente: si el enganche de merma ya no está, no hace nada.
-- No borra fn_fdi_capital_merma_a_devolver / fn_fdi_registrar_devolucion_merma
-- (quedan por si hace falta historial o un flujo aparte).
-- ============================================================================

BEGIN;

DO $patch$
DECLARE
    v text;
    v_nueva text;
BEGIN
    -- Preview: quitar capital_merma / ganancia_neta del jsonb
    v := pg_get_functiondef(
        'public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');

    IF position('capital_merma_a_devolver' IN v) > 0
       OR position('fn_fdi_capital_merma_a_devolver' IN v) > 0 THEN
        v_nueva := replace(v,
            E'    v_capital      jsonb := ''[]''::jsonb;\n    v_merma        jsonb := ''[]''::jsonb;\n    v_litros       numeric := 0;',
            E'    v_capital      jsonb := ''[]''::jsonb;\n    v_litros       numeric := 0;');

        v_nueva := replace(v_nueva,
            E'        v_capital := public.fn_fdi_capital_a_devolver(\n            p_id_tienda, p_id_producto, v_iso, v_litros, NULL);\n        v_merma := public.fn_fdi_capital_merma_a_devolver(\n            p_id_tienda, p_id_producto, v_iso, GREATEST(v_venta - v_costo, 0), NULL);',
            E'        v_capital := public.fn_fdi_capital_a_devolver(\n            p_id_tienda, p_id_producto, v_iso, v_litros, NULL);');

        v_nueva := replace(v_nueva,
            E'        ''capital_a_devolver'',    v_capital,\n        ''capital_merma_a_devolver'', v_merma,\n        ''capital_merma'', COALESCE((SELECT sum((e->>''monto'')::numeric) FROM jsonb_array_elements(v_merma) e), 0),\n        ''ganancia_neta'', GREATEST(v_venta - v_costo - COALESCE((SELECT sum((e->>''monto'')::numeric) FROM jsonb_array_elements(v_merma) e), 0), 0),\n        ''motivo_no_liquidable'',  v_motivo);',
            E'        ''capital_a_devolver'',    v_capital,\n        ''motivo_no_liquidable'',  v_motivo);');

        IF position('capital_merma_a_devolver' IN v_nueva) > 0
           OR position('fn_fdi_capital_merma_a_devolver' IN v_nueva) > 0
           OR position('v_merma' IN v_nueva) > 0 THEN
            RAISE EXCEPTION '10: no pude quitar merma del preview';
        END IF;

        EXECUTE v_nueva;
    END IF;

    -- Crear: no registrar devolución de merma ni bajar ganancia por merma
    v := pg_get_functiondef(
        'public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');

    IF position('fn_fdi_registrar_devolucion_merma' IN v) > 0 THEN
        v_nueva := replace(v,
            E'    v_capital         jsonb := ''[]''::jsonb;\n    v_merma_res       jsonb := ''[]''::jsonb;\n    v_capital_merma   numeric := 0;\n    v_cantidad_tanque numeric := 0;',
            E'    v_capital         jsonb := ''[]''::jsonb;\n    v_cantidad_tanque numeric := 0;');

        v_nueva := replace(v_nueva,
            E'    v_capital := public.fn_fdi_registrar_devolucion_capital(\n        p_id_tienda, p_id_producto, v_iso, v_id_liquidacion,\n        v_cantidad_tanque, v_destinos);\n    v_merma_res := public.fn_fdi_registrar_devolucion_merma(\n        p_id_tienda, p_id_producto, v_iso, v_id_liquidacion,\n        v_ganancia, v_destinos);\n    v_capital_merma := COALESCE((v_merma_res->>''capital_merma'')::numeric, 0);',
            E'    v_capital := public.fn_fdi_registrar_devolucion_capital(\n        p_id_tienda, p_id_producto, v_iso, v_id_liquidacion,\n        v_cantidad_tanque, v_destinos);');

        v_nueva := replace(v_nueva,
            E'        ''capital_devuelto'',  v_capital,\n        ''capital_merma'',      v_capital_merma,\n        ''capital_merma_devuelto'', COALESCE(v_merma_res->''filas'', ''[]''::jsonb),\n        ''ganancia_neta'',      round(GREATEST(v_ganancia - v_capital_merma, 0), 2),\n        ''observacion'',       v_observacion);',
            E'        ''capital_devuelto'',  v_capital,\n        ''observacion'',       v_observacion);');

        IF position('fn_fdi_registrar_devolucion_merma' IN v_nueva) > 0
           OR position('v_merma_res' IN v_nueva) > 0
           OR position('v_capital_merma' IN v_nueva) > 0 THEN
            RAISE EXCEPTION '10: no pude quitar merma de crear liquidación';
        END IF;

        EXECUTE v_nueva;
    END IF;
END;
$patch$;

DO $chk$
BEGIN
    IF position('fn_fdi_capital_merma_a_devolver' IN
         pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure)
       ) > 0
       OR position('capital_merma_a_devolver' IN
         pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure)
       ) > 0 THEN
        RAISE EXCEPTION '10: preview sigue exponiendo merma';
    END IF;
    IF position('fn_fdi_registrar_devolucion_merma' IN
         pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure)
       ) > 0 THEN
        RAISE EXCEPTION '10: crear sigue registrando merma';
    END IF;
END;
$chk$;

COMMIT;
