-- ============================================================================
-- 08_merma_liquidacion_combustible.sql
-- Plan: cobertura-mermas-ganancia.md
--
-- 1) Cálculo de solo lectura: capital de merma cubrible con ganancia.
-- 2) Registrar devoluciones con tipo_origen='merma' (y marcar venta).
-- 3) Preview y crear liquidación combustible: capital_merma + ganancia_neta.
-- Sin cambiar la firma de 11 parámetros de crear.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) Capital de merma a devolver (tope = ganancia disponible)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_capital_merma_a_devolver(
    p_id_tienda           bigint,
    p_id_producto         bigint,
    p_isotanque           text,
    p_ganancia_disponible numeric,
    p_excluir_liquidacion bigint DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_iso     text := public.fn_combustible_normalizar(p_isotanque);
    v_pend_u  numeric := 0;
    v_tope    numeric := GREATEST(COALESCE(p_ganancia_disponible, 0), 0);
    v_out     jsonb := '[]'::jsonb;
    v_bruto   jsonb;
    v_fila    jsonb;
    v_monto   numeric;
    v_sum     numeric := 0;
    v_factor  numeric;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;
    IF v_iso IS NULL OR v_tope <= 0 THEN
        RETURN v_out;
    END IF;

    SELECT COALESCE(m.unidades_pendientes, 0)
      INTO v_pend_u
      FROM public.fdi_v_merma_capital_pendiente m
     WHERE m.id_tienda = p_id_tienda
       AND m.id_producto = p_id_producto
       AND m.isotanque = v_iso;

    IF COALESCE(v_pend_u, 0) <= 0 THEN
        RETURN v_out;
    END IF;

    -- Misma atribución FIFO que las ventas, sobre las unidades de merma pendientes.
    v_bruto := public.fn_fdi_capital_a_devolver(
        p_id_tienda, p_id_producto, v_iso, v_pend_u, p_excluir_liquidacion);

    SELECT COALESCE(sum((e->>'monto')::numeric), 0)
      INTO v_sum
      FROM jsonb_array_elements(v_bruto) e;

    IF v_sum <= 0 THEN
        RETURN v_out;
    END IF;

    v_factor := LEAST(1, v_tope / v_sum);

    FOR v_fila IN SELECT value FROM jsonb_array_elements(v_bruto)
    LOOP
        v_monto := round((v_fila->>'monto')::numeric * v_factor, 2);
        IF v_monto <= 0 THEN
            CONTINUE;
        END IF;
        v_out := v_out || jsonb_build_array(jsonb_build_object(
            'id_compra_linea', (v_fila->>'id_compra_linea')::bigint,
            'cantidad', (v_fila->>'cantidad')::numeric * v_factor,
            'id_inversor', (v_fila->>'id_inversor')::bigint,
            'nombre', v_fila->>'nombre',
            'via', v_fila->>'via',
            'id_aporte', (v_fila->>'id_aporte')::bigint,
            'id_pago', (v_fila->>'id_pago')::bigint,
            'moneda', v_fila->>'moneda',
            'monto', v_monto,
            'pendiente', (v_fila->>'pendiente')::numeric,
            'tipo_origen', 'merma'
        ));
    END LOOP;

    RETURN v_out;
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_capital_merma_a_devolver(bigint, bigint, text, numeric, bigint) IS
    'Capital de merma pendiente del isotanque, atribuido FIFO y topeado por la ganancia disponible. Solo lectura.';

REVOKE ALL ON FUNCTION public.fn_fdi_capital_merma_a_devolver(bigint, bigint, text, numeric, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_fdi_capital_merma_a_devolver(bigint, bigint, text, numeric, bigint)
    TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2) Registrar devoluciones de merma (después de las de venta)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_registrar_devolucion_merma(
    p_id_tienda      bigint,
    p_id_producto    bigint,
    p_isotanque      text,
    p_id_liquidacion bigint,
    p_ganancia_bruta numeric,
    p_destinos       jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_iso     text := public.fn_combustible_normalizar(p_isotanque);
    v_tienda  bigint;
    v_detalle bigint;
    v_fila    jsonb;
    v_elem    record;
    v_dest    text;
    v_cuenta  bigint;
    v_medio   smallint;
    v_n       integer;
    v_mov     bigint;
    v_uid     uuid := auth.uid();
    v_total   numeric := 0;
BEGIN
    SELECT l.id_tienda INTO v_tienda
      FROM public.fdi_dat_liquidacion l
     WHERE l.id = p_id_liquidacion
       FOR UPDATE;
    IF v_tienda IS NULL OR v_tienda <> p_id_tienda THEN
        RAISE EXCEPTION 'La liquidación % no es de la tienda %', p_id_liquidacion, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_inversor_devolucion d
         WHERE d.id_liquidacion = p_id_liquidacion
           AND d.tipo_origen = 'merma'
    ) THEN
        RETURN jsonb_build_object(
            'filas', COALESCE((
                SELECT jsonb_agg(to_jsonb(v) ORDER BY v.id)
                  FROM public.fdi_v_devolucion_capital v
                 WHERE v.id_liquidacion = p_id_liquidacion
                   AND v.tipo_origen = 'merma'
            ), '[]'::jsonb),
            'capital_merma', COALESCE((
                SELECT sum(v.monto)
                  FROM public.fdi_v_devolucion_capital v
                 WHERE v.id_liquidacion = p_id_liquidacion
                   AND v.tipo_origen = 'merma'
            ), 0)
        );
    END IF;

    SELECT count(*) INTO v_n
      FROM (
          SELECT (e->>'id_inversor')::bigint AS id_inversor
            FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) e
           GROUP BY 1
          HAVING count(*) > 1
      ) dup;
    IF v_n > 0 THEN
        RAISE EXCEPTION 'DESTINO_CAPITAL_INVALIDO: cada inversor tiene un solo destino'
            USING ERRCODE = '22023';
    END IF;

    SELECT min(d.id) INTO v_detalle
      FROM public.fdi_dat_liquidacion_detalle d
     WHERE d.id_liquidacion = p_id_liquidacion;

    FOR v_elem IN
        SELECT value
          FROM jsonb_array_elements(public.fn_fdi_capital_merma_a_devolver(
                   p_id_tienda, p_id_producto, v_iso,
                   p_ganancia_bruta, p_id_liquidacion))
    LOOP
        v_fila := v_elem.value;
        SELECT lower(btrim(e->>'destino')),
               (e->>'id_cuenta')::bigint,
               (e->>'id_medio_pago')::smallint
          INTO v_dest, v_cuenta, v_medio
          FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) e
         WHERE (e->>'id_inversor')::bigint = (v_fila->>'id_inversor')::bigint;

        v_dest := COALESCE(v_dest, 'efectivo');
        IF v_dest NOT IN ('efectivo', 'cuenta') THEN
            RAISE EXCEPTION 'DESTINO_CAPITAL_INVALIDO: el destino es efectivo o cuenta (recibido %)', v_dest
                USING ERRCODE = '22023';
        END IF;

        v_mov := NULL;
        IF v_dest = 'cuenta' THEN
            IF v_cuenta IS NULL OR v_medio IS NULL THEN
                RAISE EXCEPTION 'DESTINO_CAPITAL_INVALIDO: el abono a cuenta exige cuenta y medio de pago'
                    USING ERRCODE = '22023';
            END IF;
            IF NOT EXISTS (
                SELECT 1 FROM public.fdi_dat_cuenta c
                 WHERE c.id = v_cuenta
                   AND c.id_tienda = p_id_tienda
                   AND c.id_inversor = (v_fila->>'id_inversor')::bigint
                   AND c.activo
            ) THEN
                RAISE EXCEPTION 'DESTINO_CAPITAL_INVALIDO: la cuenta % no está activa para ese inversor', v_cuenta
                    USING ERRCODE = '42501';
            END IF;
            v_mov := public._fdi_aplicar_movimiento(
                p_id_tienda, v_cuenta, v_medio, v_fila->>'moneda',
                (v_fila->>'monto')::numeric, 'devolucion_capital',
                p_id_liquidacion := p_id_liquidacion,
                p_observacion := 'Capital de merma del isotanque ' || v_iso);
        ELSE
            v_cuenta := NULL;
            v_medio := NULL;
        END IF;

        INSERT INTO public.fdi_dat_inversor_devolucion (
            id_tienda, id_liquidacion, id_detalle, id_inversor,
            id_aporte, id_pago, id_compra_linea, isotanque, moneda,
            monto, cantidad, tipo_origen, destino, id_cuenta, id_medio_pago, id_movimiento,
            pagado_at, pagado_por, nombre_snapshot, created_by
        ) VALUES (
            p_id_tienda, p_id_liquidacion, v_detalle, (v_fila->>'id_inversor')::bigint,
            (v_fila->>'id_aporte')::bigint, (v_fila->>'id_pago')::bigint,
            (v_fila->>'id_compra_linea')::bigint, v_iso, v_fila->>'moneda',
            (v_fila->>'monto')::numeric, (v_fila->>'cantidad')::numeric,
            'merma', v_dest, v_cuenta, v_medio, v_mov,
            CASE WHEN v_dest = 'cuenta' THEN now() END,
            CASE WHEN v_dest = 'cuenta' THEN v_uid END,
            COALESCE(v_fila->>'nombre', ''),
            v_uid
        );

        v_total := v_total + (v_fila->>'monto')::numeric;
    END LOOP;

    IF v_total > 0 THEN
        UPDATE public.fdi_dat_liquidacion
           SET ganancia_reporte = GREATEST(ganancia_reporte - v_total, 0)
         WHERE id = p_id_liquidacion;
    END IF;

    RETURN jsonb_build_object(
        'filas', COALESCE((
            SELECT jsonb_agg(to_jsonb(v) ORDER BY v.id)
              FROM public.fdi_v_devolucion_capital v
             WHERE v.id_liquidacion = p_id_liquidacion
               AND v.tipo_origen = 'merma'
        ), '[]'::jsonb),
        'capital_merma', v_total
    );
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_registrar_devolucion_merma(bigint,bigint,text,bigint,numeric,jsonb) IS
    'Escribe devoluciones tipo_origen=merma topeadas por ganancia_bruta y baja ganancia_reporte. La llama crear liquidación combustible.';

REVOKE ALL ON FUNCTION public.fn_fdi_registrar_devolucion_merma(bigint,bigint,text,bigint,numeric,jsonb)
    FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3) Marcar tipo_origen=venta en el registrar de capital por ventas
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_registrar_devolucion_capital(
    p_id_tienda     bigint,
    p_id_producto   bigint,
    p_isotanque     text,
    p_id_liquidacion bigint,
    p_cantidad      numeric,
    p_destinos      jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_iso     text := public.fn_combustible_normalizar(p_isotanque);
    v_tienda  bigint;
    v_detalle bigint;
    v_fila    jsonb;
    v_elem    record;
    v_dest    text;
    v_cuenta  bigint;
    v_medio   smallint;
    v_n       integer;
    v_mov     bigint;
    v_id      bigint;
    v_uid     uuid := auth.uid();
BEGIN
    SELECT l.id_tienda INTO v_tienda
      FROM public.fdi_dat_liquidacion l
     WHERE l.id = p_id_liquidacion
       FOR UPDATE;
    IF v_tienda IS NULL OR v_tienda <> p_id_tienda THEN
        RAISE EXCEPTION 'La liquidación % no es de la tienda %', p_id_liquidacion, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_liquidacion_combustible lc
         WHERE lc.id_liquidacion = p_id_liquidacion
           AND (lc.id_producto <> p_id_producto OR lc.isotanque <> v_iso)
    ) THEN
        RAISE EXCEPTION 'La liquidación % es de otro isotanque', p_id_liquidacion
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_inversor_devolucion d
         WHERE d.id_liquidacion = p_id_liquidacion
           AND d.tipo_origen = 'venta'
    ) THEN
        RETURN COALESCE((
            SELECT jsonb_agg(to_jsonb(v) ORDER BY v.id)
              FROM public.fdi_v_devolucion_capital v
             WHERE v.id_liquidacion = p_id_liquidacion
               AND v.tipo_origen = 'venta'
        ), '[]'::jsonb);
    END IF;

    SELECT count(*) INTO v_n
      FROM (
          SELECT (e->>'id_inversor')::bigint AS id_inversor
            FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) e
           GROUP BY 1
          HAVING count(*) > 1
      ) dup;
    IF v_n > 0 THEN
        RAISE EXCEPTION 'DESTINO_CAPITAL_INVALIDO: cada inversor tiene un solo destino'
            USING ERRCODE = '22023';
    END IF;

    SELECT min(d.id) INTO v_detalle
      FROM public.fdi_dat_liquidacion_detalle d
     WHERE d.id_liquidacion = p_id_liquidacion;

    FOR v_elem IN
        SELECT value
          FROM jsonb_array_elements(public.fn_fdi_capital_a_devolver(
                   p_id_tienda, p_id_producto, v_iso, p_cantidad, p_id_liquidacion))
    LOOP
        v_fila := v_elem.value;
        SELECT lower(btrim(e->>'destino')),
               (e->>'id_cuenta')::bigint,
               (e->>'id_medio_pago')::smallint
          INTO v_dest, v_cuenta, v_medio
          FROM jsonb_array_elements(COALESCE(p_destinos, '[]'::jsonb)) e
         WHERE (e->>'id_inversor')::bigint = (v_fila->>'id_inversor')::bigint;

        v_dest := COALESCE(v_dest, 'efectivo');
        IF v_dest NOT IN ('efectivo', 'cuenta') THEN
            RAISE EXCEPTION 'DESTINO_CAPITAL_INVALIDO: el destino es efectivo o cuenta (recibido %)', v_dest
                USING ERRCODE = '22023';
        END IF;

        v_mov := NULL;
        IF v_dest = 'cuenta' THEN
            IF v_cuenta IS NULL OR v_medio IS NULL THEN
                RAISE EXCEPTION 'DESTINO_CAPITAL_INVALIDO: el abono a cuenta exige cuenta y medio de pago'
                    USING ERRCODE = '22023';
            END IF;
            IF NOT EXISTS (
                SELECT 1 FROM public.fdi_dat_cuenta c
                 WHERE c.id = v_cuenta
                   AND c.id_tienda = p_id_tienda
                   AND c.id_inversor = (v_fila->>'id_inversor')::bigint
                   AND c.activo
            ) THEN
                RAISE EXCEPTION 'DESTINO_CAPITAL_INVALIDO: la cuenta % no está activa para ese inversor', v_cuenta
                    USING ERRCODE = '42501';
            END IF;
            v_mov := public._fdi_aplicar_movimiento(
                p_id_tienda, v_cuenta, v_medio, v_fila->>'moneda',
                (v_fila->>'monto')::numeric, 'devolucion_capital',
                p_id_liquidacion := p_id_liquidacion,
                p_observacion := 'Devolución de capital del isotanque ' || v_iso);
        ELSE
            v_cuenta := NULL;
            v_medio := NULL;
        END IF;

        INSERT INTO public.fdi_dat_inversor_devolucion (
            id_tienda, id_liquidacion, id_detalle, id_inversor,
            id_aporte, id_pago, id_compra_linea, isotanque, moneda,
            monto, cantidad, tipo_origen, destino, id_cuenta, id_medio_pago, id_movimiento,
            pagado_at, pagado_por, nombre_snapshot, created_by
        ) VALUES (
            p_id_tienda, p_id_liquidacion, v_detalle, (v_fila->>'id_inversor')::bigint,
            (v_fila->>'id_aporte')::bigint, (v_fila->>'id_pago')::bigint,
            (v_fila->>'id_compra_linea')::bigint, v_iso, v_fila->>'moneda',
            (v_fila->>'monto')::numeric, (v_fila->>'cantidad')::numeric,
            'venta', v_dest, v_cuenta, v_medio, v_mov,
            CASE WHEN v_dest = 'cuenta' THEN now() END,
            CASE WHEN v_dest = 'cuenta' THEN v_uid END,
            COALESCE(v_fila->>'nombre', ''),
            v_uid
        ) RETURNING id INTO v_id;
    END LOOP;

    RETURN COALESCE((
        SELECT jsonb_agg(to_jsonb(v) ORDER BY v.id)
          FROM public.fdi_v_devolucion_capital v
         WHERE v.id_liquidacion = p_id_liquidacion
           AND v.tipo_origen = 'venta'
    ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_fdi_registrar_devolucion_capital(bigint,bigint,text,bigint,numeric,jsonb)
    FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4) Enganche en preview y crear (misma firma)
-- ---------------------------------------------------------------------------
DO $patch$
DECLARE
    v text;
    v_nueva text;
BEGIN
    -- Preview: capital_merma_a_devolver + ganancia_neta
    v := pg_get_functiondef(
        'public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');

    IF position('capital_merma_a_devolver' IN v) = 0 THEN
        v_nueva := replace(v,
            E'    v_capital      jsonb := ''[]''::jsonb;\n    v_litros       numeric := 0;',
            E'    v_capital      jsonb := ''[]''::jsonb;\n    v_merma        jsonb := ''[]''::jsonb;\n    v_litros       numeric := 0;');

        v_nueva := replace(v_nueva,
            E'        v_capital := public.fn_fdi_capital_a_devolver(\n            p_id_tienda, p_id_producto, v_iso, v_litros, NULL);',
            E'        v_capital := public.fn_fdi_capital_a_devolver(\n            p_id_tienda, p_id_producto, v_iso, v_litros, NULL);\n        v_merma := public.fn_fdi_capital_merma_a_devolver(\n            p_id_tienda, p_id_producto, v_iso, GREATEST(v_venta - v_costo, 0), NULL);');

        v_nueva := replace(v_nueva,
            E'        ''capital_a_devolver'',    v_capital,\n        ''motivo_no_liquidable'',  v_motivo);',
            E'        ''capital_a_devolver'',    v_capital,\n        ''capital_merma_a_devolver'', v_merma,\n        ''capital_merma'', COALESCE((SELECT sum((e->>''monto'')::numeric) FROM jsonb_array_elements(v_merma) e), 0),\n        ''ganancia_neta'', GREATEST(v_venta - v_costo - COALESCE((SELECT sum((e->>''monto'')::numeric) FROM jsonb_array_elements(v_merma) e), 0), 0),\n        ''motivo_no_liquidable'',  v_motivo);');

        IF position('capital_merma_a_devolver' IN v_nueva) = 0
           OR position('v_merma :=' IN v_nueva) = 0 THEN
            RAISE EXCEPTION '08: no pude parchear el preview (capital_merma)';
        END IF;

        EXECUTE v_nueva;
    END IF;

    -- Crear: tras capital de venta, registrar merma
    v := pg_get_functiondef(
        'public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');

    IF position('fn_fdi_registrar_devolucion_merma' IN v) = 0 THEN
        v_nueva := replace(v,
            E'    v_capital         jsonb := ''[]''::jsonb;\n    v_cantidad_tanque numeric := 0;',
            E'    v_capital         jsonb := ''[]''::jsonb;\n    v_merma_res       jsonb := ''[]''::jsonb;\n    v_capital_merma   numeric := 0;\n    v_cantidad_tanque numeric := 0;');

        v_nueva := replace(v_nueva,
            E'    v_capital := public.fn_fdi_registrar_devolucion_capital(\n        p_id_tienda, p_id_producto, v_iso, v_id_liquidacion,\n        v_cantidad_tanque, v_destinos);',
            E'    v_capital := public.fn_fdi_registrar_devolucion_capital(\n        p_id_tienda, p_id_producto, v_iso, v_id_liquidacion,\n        v_cantidad_tanque, v_destinos);\n    v_merma_res := public.fn_fdi_registrar_devolucion_merma(\n        p_id_tienda, p_id_producto, v_iso, v_id_liquidacion,\n        v_ganancia, v_destinos);\n    v_capital_merma := COALESCE((v_merma_res->>''capital_merma'')::numeric, 0);');

        v_nueva := replace(v_nueva,
            E'        ''capital_devuelto'',  v_capital,\n        ''observacion'',       v_observacion);',
            E'        ''capital_devuelto'',  v_capital,\n        ''capital_merma'',      v_capital_merma,\n        ''capital_merma_devuelto'', COALESCE(v_merma_res->''filas'', ''[]''::jsonb),\n        ''ganancia_neta'',      round(GREATEST(v_ganancia - v_capital_merma, 0), 2),\n        ''observacion'',       v_observacion);');

        IF position('fn_fdi_registrar_devolucion_merma' IN v_nueva) = 0
           OR position('v_merma_res' IN v_nueva) = 0 THEN
            RAISE EXCEPTION '08: no pude enganchar registrar merma en crear';
        END IF;

        EXECUTE v_nueva;
    END IF;
END;
$patch$;

DO $chk$
BEGIN
    IF to_regprocedure('public.fn_fdi_capital_merma_a_devolver(bigint,bigint,text,numeric,bigint)') IS NULL THEN
        RAISE EXCEPTION '08: falta fn_fdi_capital_merma_a_devolver';
    END IF;
    IF to_regprocedure('public.fn_fdi_registrar_devolucion_merma(bigint,bigint,text,bigint,numeric,jsonb)') IS NULL THEN
        RAISE EXCEPTION '08: falta fn_fdi_registrar_devolucion_merma';
    END IF;
    IF position('fn_fdi_registrar_devolucion_merma' IN
         pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure)
       ) = 0 THEN
        RAISE EXCEPTION '08: crear no llama a registrar merma';
    END IF;
    IF position('capital_merma_a_devolver' IN
         pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure)
       ) = 0 THEN
        RAISE EXCEPTION '08: preview no expone capital_merma_a_devolver';
    END IF;
END;
$chk$;
