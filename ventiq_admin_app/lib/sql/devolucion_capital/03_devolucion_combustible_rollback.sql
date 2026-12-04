-- ============================================================================
-- 03_devolucion_combustible_rollback.sql — deshace 03_devolucion_combustible.sql
-- Quita la tabla, las dos vistas, el tipo devolucion_capital y el enganche
-- de las dos funciones de liquidación por isotanque. La firma sigue en 11.
-- No corre si ya hay capital declarado o un movimiento de ese tipo.
-- ============================================================================

BEGIN;

DO $datos$
BEGIN
    IF EXISTS (SELECT 1 FROM public.fdi_dat_inversor_devolucion) THEN
        RAISE EXCEPTION 'Hay devoluciones de capital: no se revierte esta fase';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_movimiento WHERE tipo = 'devolucion_capital'
    ) THEN
        RAISE EXCEPTION 'Hay movimientos devolucion_capital: no se revierte esta fase';
    END IF;
END;
$datos$;

DO $desenganche$
DECLARE
    v text;
    v_nueva text;
BEGIN
    v := pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure);
    IF position('capital_a_devolver' IN v) > 0 THEN
        v_nueva := replace(
            v,
            '        ''puede_liquidar'',        v_puede,' || E'\n' ||
            '        ''capital_a_devolver'',    v_capital,' || E'\n' ||
            '        ''motivo_no_liquidable'',  v_motivo);',
            '        ''puede_liquidar'',        v_puede,' || E'\n' ||
            '        ''motivo_no_liquidable'',  v_motivo);');
        IF v_nueva = v THEN
            RAISE EXCEPTION 'No pude quitar capital_a_devolver del preview';
        END IF;
        v := v_nueva;
        v_nueva := replace(
            v,
            '    IF v_cant = 0 OR jsonb_array_length(v_mixtas) > 0 THEN' || E'\n' ||
            '        v_capital := ''[]''::jsonb;' || E'\n' ||
            '    ELSE' || E'\n' ||
            '        SELECT COALESCE(sum((o->>''cantidad_asignada'')::numeric), 0)' || E'\n' ||
            '          INTO v_litros' || E'\n' ||
            '          FROM jsonb_array_elements(v_ordenes) o;' || E'\n' ||
            '        v_capital := public.fn_fdi_capital_a_devolver(' || E'\n' ||
            '            p_id_tienda, p_id_producto, v_iso, v_litros, NULL);' || E'\n' ||
            '    END IF;' || E'\n\n' ||
            '    RETURN jsonb_build_object(',
            '    RETURN jsonb_build_object(');
        IF v_nueva = v THEN
            RAISE EXCEPTION 'No pude quitar el cálculo de capital del preview';
        END IF;
        v := replace(
            v_nueva,
            E'v_motivo       text;\n    v_capital      jsonb := ''[]''::jsonb;\n    v_litros       numeric := 0;',
            'v_motivo       text;');
        IF position('fn_fdi_capital_a_devolver' IN v) > 0
           OR position('capital_a_devolver' IN v) > 0
           OR position('INSERT INTO' IN v) > 0
           OR position('UPDATE public.' IN v) > 0
           OR position('DELETE FROM' IN v) > 0 THEN
            RAISE EXCEPTION 'El preview no quedó de solo lectura';
        END IF;
        EXECUTE v;
    END IF;

    v := pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure);
    IF position('fn_fdi_registrar_devolucion_capital' IN v) > 0 THEN
        v_nueva := replace(
            v,
            '''capital_devuelto'', COALESCE((' || E'\n' ||
            '                SELECT jsonb_agg(to_jsonb(dv) ORDER BY dv.id)' || E'\n' ||
            '                  FROM public.fdi_v_devolucion_capital dv' || E'\n' ||
            '                 WHERE dv.id_liquidacion = v_existente' || E'\n' ||
            '            ), ''[]''::jsonb),' || E'\n' ||
            '            ''mensaje'',         ''Liquidación ya registrada con esa clave: no se duplicó nada'');',
            '''mensaje'',         ''Liquidación ya registrada con esa clave: no se duplicó nada'');');
        IF v_nueva = v THEN
            RAISE EXCEPTION 'No pude quitar capital_devuelto de la clave repetida';
        END IF;
        v := v_nueva;

        v_nueva := replace(
            v,
            '        ''ventas_congeladas'', v_congeladas,' || E'\n' ||
            '        ''capital_devuelto'',  v_capital,' || E'\n' ||
            '        ''observacion'',       v_observacion);',
            '        ''ventas_congeladas'', v_congeladas,' || E'\n' ||
            '        ''observacion'',       v_observacion);');
        IF position('capital_devuelto' IN v_nueva) > 0 THEN
            RAISE EXCEPTION 'Quedó capital_devuelto en la liquidación';
        END IF;
        v := v_nueva;

        v_nueva := replace(
            v,
            '    WHERE id = v_id_liquidacion;' || E'\n\n' ||
            '    SELECT COALESCE(sum(e.cantidad_asignada), 0)' || E'\n' ||
            '      INTO v_cantidad_tanque' || E'\n' ||
            '      FROM _fdi_comb_elig e;' || E'\n' ||
            '    v_capital := public.fn_fdi_registrar_devolucion_capital(' || E'\n' ||
            '        p_id_tienda, p_id_producto, v_iso, v_id_liquidacion,' || E'\n' ||
            '        v_cantidad_tanque, v_destinos);' || E'\n\n' ||
            '    RETURN jsonb_build_object(',
            '     WHERE id = v_id_liquidacion;' || E'\n\n' ||
            '    RETURN jsonb_build_object(');
        IF position('fn_fdi_registrar_devolucion_capital' IN v_nueva) > 0 THEN
            RAISE EXCEPTION 'No pude quitar la llamada a la devolución';
        END IF;
        v := v_nueva;

        v_nueva := replace(
            v,
            'IF p_detalle IS NULL OR jsonb_typeof(p_detalle) = ''array'' THEN' || E'\n' ||
            '        v_pagos := COALESCE(p_detalle, ''[]''::jsonb);' || E'\n' ||
            '        v_destinos := ''[]''::jsonb;' || E'\n' ||
            '    ELSIF jsonb_typeof(p_detalle) = ''object'' THEN' || E'\n' ||
            '        v_pagos := COALESCE(p_detalle->''pagos'', ''[]''::jsonb);' || E'\n' ||
            '        v_destinos := COALESCE(p_detalle->''destinos_capital'', ''[]''::jsonb);' || E'\n' ||
            '        IF jsonb_typeof(v_pagos) <> ''array'' OR jsonb_typeof(v_destinos) <> ''array'' THEN' || E'\n' ||
            '            RAISE EXCEPTION ''DETALLE_INVALIDO: pagos y destinos_capital deben ser listas''' || E'\n' ||
            '                USING ERRCODE = ''22023'';' || E'\n' ||
            '        END IF;' || E'\n' ||
            '    ELSE' || E'\n' ||
            '        RAISE EXCEPTION ''DETALLE_INVALIDO: el detalle debe ser una lista de pagos o un objeto con pagos y destinos_capital''' || E'\n' ||
            '            USING ERRCODE = ''22023'';' || E'\n' ||
            '    END IF;' || E'\n\n' ||
            '    FOR v_det IN SELECT * FROM jsonb_array_elements(v_pagos)',
            'FOR v_det IN SELECT * FROM jsonb_array_elements(COALESCE(p_detalle, ''[]''::jsonb))');
        IF v_nueva = v THEN
            RAISE EXCEPTION 'No pude devolver el detalle a una lista de pagos';
        END IF;
        v := replace(
            v_nueva,
            'jsonb_array_elements(v_pagos)',
            'jsonb_array_elements(COALESCE(p_detalle, ''[]''::jsonb))');
        v := replace(
            v,
            E'v_congeladas      integer;\n    v_pagos           jsonb;\n    v_destinos        jsonb;\n    v_capital         jsonb := ''[]''::jsonb;\n    v_cantidad_tanque numeric := 0;',
            'v_congeladas      integer;');

        IF position('fn_fdi_registrar_devolucion_capital' IN v) > 0
           OR position('destinos_capital' IN v) > 0
           OR position('v_pagos' IN v) > 0
           OR position('ALTER TABLE' IN v) > 0
           OR position('VENTA_MIXTA' IN v) = 0
           OR position('CONGELADO_INCOMPLETO' IN v) = 0
           OR position('fdi_dat_liquidacion_orden' IN v) = 0 THEN
            RAISE EXCEPTION 'La liquidación no quedó como estaba';
        END IF;
        EXECUTE v;
    END IF;
END;
$desenganche$;

DROP FUNCTION IF EXISTS public.fn_fdi_pagar_devolucion(bigint, text, text, numeric);
DROP FUNCTION IF EXISTS public.fn_fdi_registrar_devolucion_capital(bigint, bigint, text, bigint, numeric, jsonb);
DROP FUNCTION IF EXISTS public.fn_fdi_capital_a_devolver(bigint, bigint, text, numeric, bigint);

DROP VIEW IF EXISTS public.fdi_v_devolucion_capital;
DROP VIEW IF EXISTS public.fdi_v_capital_pendiente;

DROP TRIGGER IF EXISTS trg_fdi_devolucion_guardar ON public.fdi_dat_inversor_devolucion;
DROP FUNCTION IF EXISTS public.fn_fdi_devolucion_guardar();
DROP TABLE IF EXISTS public.fdi_dat_inversor_devolucion;

ALTER TABLE public.fdi_dat_movimiento
    DROP CONSTRAINT IF EXISTS fdi_dat_movimiento_tipo_check;
ALTER TABLE public.fdi_dat_movimiento
    ADD CONSTRAINT fdi_dat_movimiento_tipo_check
    CHECK (tipo::text = ANY (ARRAY[
        'liquidacion',
        'transferencia_salida',
        'transferencia_entrada',
        'comision_transferencia',
        'extraccion_inversion',
        'ingreso_manual',
        'ajuste',
        'ajuste_correccion',
        'gasto',
        'devolucion_inversion',
        'pago_compra',
        'devolucion_compra',
        'abono_inversor',
        'retiro'
    ]::text[]));

COMMENT ON FUNCTION public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)
    IS 'Preview de la liquidación por isotanque: mismas órdenes y cifras que escribiría fn_fdi_crear_liquidacion_combustible, más ordenes_ya_liquidadas y ventas_mixtas (informativos) y sin_asignar del producto. STABLE: no escribe.';

COMMENT ON FUNCTION public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)
    IS 'Liquida fondo/ganancia de las ventas de un isotanque en un periodo: mismas cifras y reparto que la global, inserta las órdenes en fdi_dat_liquidacion_orden (no-solape gratis) y congela fdi_dat_combustible_venta con id_liquidacion. Todo en una transacción. Rechaza VENTA_MIXTA, exige SOLO_DUENO si hay ganancia retirada e idempotencia por clave.';

DO $fin$
DECLARE
    v_args integer;
    v_preview text;
    v_crear text;
BEGIN
    SELECT COALESCE(array_length(p.proargnames, 1), 0) INTO v_args
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = 'fn_fdi_crear_liquidacion_combustible';
    IF v_args <> 11 THEN
        RAISE EXCEPTION 'La liquidación quedó con % argumentos', v_args;
    END IF;
    v_preview := pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure);
    v_crear := pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure);
    IF position('capital_a_devolver' IN v_preview) > 0
       OR position('fn_fdi_registrar_devolucion_capital' IN v_crear) > 0
       OR to_regclass('public.fdi_dat_inversor_devolucion') IS NOT NULL
       OR to_regclass('public.fdi_v_capital_pendiente') IS NOT NULL THEN
        RAISE EXCEPTION 'La fase 3 no se revirtió del todo';
    END IF;
END;
$fin$;

COMMIT;
