-- ============================================================================
-- 04_liquidacion_general_rollback.sql — deshace 04_liquidacion_general.sql
-- Quita el FIFO congelado, la vista de pendiente, el tipo reparto_ganancia
-- y el enganche de fn_fdi_crear_liquidacion. La firma sigue en 11.
-- No corre si ya hay capital de esta fase o un movimiento reparto_ganancia.
-- ============================================================================

BEGIN;

DO $datos$
BEGIN
    IF EXISTS (SELECT 1 FROM public.fdi_dat_venta_linea) THEN
        RAISE EXCEPTION 'Hay FIFO congelado: no se revierte esta fase';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_movimiento WHERE tipo = 'reparto_ganancia'
    ) THEN
        RAISE EXCEPTION 'Hay movimientos reparto_ganancia: no se revierte esta fase';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_inversor_devolucion WHERE isotanque IS NULL
    ) THEN
        RAISE EXCEPTION 'Hay devolución de capital sin isotanque: no se revierte esta fase';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_inversor_reparto
         WHERE destino <> 'efectivo' OR remanente <> 0 OR remanente_pagado
    ) THEN
        RAISE EXCEPTION 'Hay reparto con destino o remanente: no se revierte esta fase';
    END IF;
END;
$datos$;

DO $desenganche$
DECLARE
    v text;
    v_nueva text;
BEGIN
    v := pg_get_functiondef('public.fn_fdi_crear_liquidacion(bigint,date,date,text,bigint,jsonb,numeric,boolean,text,uuid,boolean)'::regprocedure);
    IF position('fn_fdi_registrar_devolucion_general' IN v) > 0 THEN
        v_nueva := replace(
            v,
            '    v_capital := public.fn_fdi_registrar_devolucion_general(' || E'\n' ||
            '        p_id_tienda, v_id_liquidacion, p_desde, p_hasta, v_modo, v_destinos_capital);' || E'\n' ||
            '    v_reparto_out := public.fn_fdi_aplicar_destino_ganancia(' || E'\n' ||
            '        v_id_liquidacion, v_destinos_ganancia);' || E'\n\n' ||
            '    INSERT INTO public.fdi_dat_liquidacion_orden (id_liquidacion, id_operacion_venta)',
            '    INSERT INTO public.fdi_dat_liquidacion_orden (id_liquidacion, id_operacion_venta)');
        IF v_nueva = v THEN
            RAISE EXCEPTION 'No pude quitar el capital de la liquidación general';
        END IF;
        v := v_nueva;
        v := replace(
            v,
            '        ''capital_devuelto'', v_capital,' || E'\n' ||
            '        ''ganancia_repartida'', v_reparto_out,' || E'\n',
            '');
        v := replace(
            v,
            ' ''capital_devuelto'', COALESCE((SELECT jsonb_agg(to_jsonb(dv) ORDER BY dv.id) FROM public.fdi_v_devolucion_capital dv WHERE dv.id_liquidacion = v_existente), ''[]''::jsonb)',
            '');
        v_nueva := replace(
            v,
            '        v_pedida := v_retirada;' || E'\n' ||
            '        SELECT COALESCE(sum(monto), 0) INTO v_retirada',
            '        SELECT COALESCE(sum(monto), 0) INTO v_retirada');
        v := v_nueva;
        v := regexp_replace(
            v,
            E'        IF v_pedida > v_retirada THEN.*?END IF;\\n',
            '',
            'n');
        v := replace(
            v,
            '    IF p_detalle IS NULL OR jsonb_typeof(p_detalle) = ''array'' THEN' || E'\n' ||
            '        v_pagos := COALESCE(p_detalle, ''[]''::jsonb);' || E'\n' ||
            '    ELSIF jsonb_typeof(p_detalle) = ''object'' THEN' || E'\n' ||
            '        v_pagos := COALESCE(p_detalle->''pagos'', ''[]''::jsonb);' || E'\n' ||
            '        v_destinos_capital := COALESCE(p_detalle->''destinos_capital'', ''[]''::jsonb);' || E'\n' ||
            '        v_destinos_ganancia := COALESCE(p_detalle->''destinos_ganancia'', ''[]''::jsonb);' || E'\n' ||
            '        IF jsonb_typeof(v_pagos) <> ''array''' || E'\n' ||
            '           OR jsonb_typeof(v_destinos_capital) <> ''array''' || E'\n' ||
            '           OR jsonb_typeof(v_destinos_ganancia) <> ''array'' THEN' || E'\n' ||
            '            RAISE EXCEPTION ''DETALLE_INVALIDO: pagos y destinos deben ser listas''' || E'\n' ||
            '                USING ERRCODE = ''22023'';' || E'\n' ||
            '        END IF;' || E'\n' ||
            '    ELSE' || E'\n' ||
            '        RAISE EXCEPTION ''DETALLE_INVALIDO: el detalle debe ser una lista de pagos o un objeto con pagos y destinos''' || E'\n' ||
            '            USING ERRCODE = ''22023'';' || E'\n' ||
            '    END IF;' || E'\n\n' ||
            '    FOR v_det IN SELECT * FROM jsonb_array_elements(v_pagos)',
            '    FOR v_det IN SELECT * FROM jsonb_array_elements(COALESCE(p_detalle, ''[]''::jsonb))');
        v := replace(
            v,
            'jsonb_array_elements(v_pagos)',
            'jsonb_array_elements(COALESCE(p_detalle, ''[]''::jsonb))');
        v := regexp_replace(
            v,
            E'\\n    v_pagos            jsonb;\\n    v_destinos_capital jsonb := ''\\[\\]''::jsonb;\\n    v_destinos_ganancia jsonb := ''\\[\\]''::jsonb;\\n    v_capital          jsonb := ''\\[\\]''::jsonb;\\n    v_reparto_out      jsonb := ''\\[\\]''::jsonb;\\n    v_pedida           numeric;',
            '');
        IF position('fn_fdi_registrar_devolucion_general' IN v) > 0
           OR position('destinos_ganancia' IN v) > 0
           OR position('v_pagos' IN v) > 0
           OR position('No hay órdenes elegibles' IN v) = 0 THEN
            RAISE EXCEPTION 'La liquidación general no quedó como estaba';
        END IF;
        EXECUTE v;
    END IF;
END;
$desenganche$;

DROP FUNCTION IF EXISTS public.fn_fdi_aplicar_destino_ganancia(bigint, jsonb);
DROP FUNCTION IF EXISTS public.fn_fdi_registrar_devolucion_general(bigint, bigint, date, date, text, jsonb);
DROP FUNCTION IF EXISTS public.fn_fdi_liquidacion_general_preview(bigint, date, date, text);
DROP FUNCTION IF EXISTS public.fn_fdi_capital_general(bigint, date, date, text, bigint);

DROP VIEW IF EXISTS public.fdi_v_pendiente_pagar;
DROP TABLE IF EXISTS public.fdi_dat_venta_linea;

ALTER TABLE public.fdi_dat_inversor_reparto
    DROP CONSTRAINT IF EXISTS fdi_reparto_destino_forma_check,
    DROP CONSTRAINT IF EXISTS fdi_reparto_remanente_check,
    DROP CONSTRAINT IF EXISTS fdi_reparto_destino_check,
    DROP CONSTRAINT IF EXISTS fdi_dat_inversor_reparto_check;
ALTER TABLE public.fdi_dat_inversor_reparto
    DROP COLUMN IF EXISTS destino,
    DROP COLUMN IF EXISTS id_cuenta,
    DROP COLUMN IF EXISTS id_medio_pago,
    DROP COLUMN IF EXISTS id_movimiento,
    DROP COLUMN IF EXISTS remanente,
    DROP COLUMN IF EXISTS remanente_pagado;
ALTER TABLE public.fdi_dat_inversor_reparto
    ADD CONSTRAINT fdi_dat_inversor_reparto_check
    CHECK ((pagado_at IS NULL) = (pagado_por IS NULL));

ALTER TABLE public.fdi_dat_inversor_devolucion
    ALTER COLUMN isotanque SET NOT NULL;

ALTER TABLE public.fdi_dat_movimiento
    DROP CONSTRAINT IF EXISTS fdi_dat_movimiento_tipo_check;
ALTER TABLE public.fdi_dat_movimiento
    ADD CONSTRAINT fdi_dat_movimiento_tipo_check
    CHECK (tipo::text = ANY (ARRAY[
        'liquidacion', 'transferencia_salida', 'transferencia_entrada',
        'comision_transferencia', 'extraccion_inversion', 'ingreso_manual',
        'ajuste', 'ajuste_correccion', 'gasto', 'devolucion_inversion',
        'pago_compra', 'devolucion_compra', 'abono_inversor', 'retiro',
        'devolucion_capital'
    ]::text[]));

COMMIT;
