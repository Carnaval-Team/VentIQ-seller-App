-- ============================================================================
-- M01 BLOQUE MESA V1 + CxC V1 para main (expansion aditiva).
-- Combina: m01_r18 (columnas + tablas idempotencia/historial con RLS),
-- m01_r21 (app_dat_obligacion_linea_v1 con RLS + 3 funciones cxc),
-- y las funciones de mesa v1 tal como viven hoy en newa (ya incluyen el
-- enrutado de r24 y lock_timeout = 3s).
-- ENMIENDA documentada del plan (bug r20): app_dat_operaciones.uuid tiene FK a
-- auth.users; el cierre inserta v_actor (auth.uid()) y NO v_uuid (clave de
-- idempotencia del cliente). En newa el defecto sigue presente; corregir alla
-- cuando se pruebe el cierre v1.
-- NO toca RLS/policies de las tablas legacy de mesa (siguen sin RLS, la
-- impresora las lee directo). Solo crea columnas, tablas nuevas y funciones.
-- Ejecutar como postgres en el SQL Editor de Supabase (main).
-- ============================================================================
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';
    END IF;
    IF to_regclass('public.app_dat_mesa_cuenta_item') IS NULL
       OR to_regclass('public.app_dat_mesa_cuenta_abierta') IS NULL THEN
        RAISE EXCEPTION 'Faltan las tablas de cuenta de mesa';
    END IF;
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'app_dat_mesa_cuenta_item'
          AND column_name = 'version_monetaria'
    ) OR to_regclass('public.app_dat_mesa_v1_idempotencia') IS NOT NULL
       OR to_regclass('public.app_dat_obligacion_linea_v1') IS NOT NULL THEN
        RAISE EXCEPTION 'La mesa/cxc v1 ya tiene parte aplicada; revisar antes de seguir';
    END IF;
    IF to_regprocedure('public.fn_config_tienda_puede_leer(bigint)') IS NULL
       OR to_regprocedure('public.fn_m01_validar_linea_v1(jsonb)') IS NULL
       OR to_regprocedure('public.fn_m01_validar_constancia_politica(bigint,bigint,text,bigint,jsonb)') IS NULL
       OR to_regprocedure('public.fn_m01_registrar_pagos_v1(jsonb)') IS NULL
       OR to_regprocedure('public.fn_cancelar_item_pedido_v2(bigint,text)') IS NULL
       OR to_regprocedure('public.fn_resolver_origen_venta(bigint,bigint)') IS NULL
       OR to_regprocedure('public.fn_cantidad_en_base(bigint,numeric)') IS NULL
       OR to_regprocedure('public.fn_disparar_comanda(bigint,bigint,numeric,bigint,bigint,bigint,uuid,text,jsonb,integer)') IS NULL THEN
        RAISE EXCEPTION 'Faltan dependencias de mesa v1';
    END IF;
    IF to_regprocedure('public.fn_descontar_venta_enrutada_v2(bigint,numeric,bigint,bigint,integer,boolean,jsonb)') IS NULL THEN
        RAISE EXCEPTION 'fn_descontar_venta_enrutada_v2 sin parametro p_ruta; aplicar el patch de ruta antes';
    END IF;
END;
$preflight$;

-- ============================================================================
-- R18: columnas version_monetaria + snapshots en cuenta/linea de mesa
-- ============================================================================

ALTER TABLE public.app_dat_mesa_cuenta_abierta
    ADD COLUMN version_monetaria text,
    ADD COLUMN id_revision_politica bigint,
    ADD COLUMN id_constancia_politica bigint;

ALTER TABLE public.app_dat_mesa_cuenta_abierta
    ADD CONSTRAINT m01_mesa_version_v1 CHECK (
        version_monetaria IS NULL
        OR (
            version_monetaria = 'producto-v1'
            AND id_revision_politica IS NOT NULL
            AND id_constancia_politica IS NOT NULL
        )
    );

ALTER TABLE public.app_dat_mesa_cuenta_item
    ADD COLUMN version_monetaria text,
    ADD COLUMN id_linea_cliente uuid,
    ADD COLUMN moneda_venta text,
    ADD COLUMN seleccion_pendiente boolean,
    ADD COLUMN precio_unitario_nativo numeric,
    ADD COLUMN descuento_manual_unitario_nativo numeric,
    ADD COLUMN importe_neto_nativo numeric,
    ADD COLUMN tasa_cambio_cup numeric,
    ADD COLUMN importe_neto_cup_equivalente numeric,
    ADD COLUMN snapshot_precio jsonb,
    ADD COLUMN snapshot_tasa jsonb,
    ADD COLUMN snapshot_ajustes jsonb;

ALTER TABLE public.app_dat_mesa_cuenta_item
    ADD CONSTRAINT m01_mesa_item_version_v1 CHECK (
        (version_monetaria IS NULL AND id_linea_cliente IS NULL AND moneda_venta IS NULL)
        OR (
            version_monetaria = 'producto-v1'
            AND id_linea_cliente IS NOT NULL
            AND moneda_venta IN ('CUP', 'USD')
            AND importe_neto_nativo IS NOT NULL
            AND snapshot_precio IS NOT NULL
        )
    );

CREATE UNIQUE INDEX m01_mesa_item_linea_cliente
    ON public.app_dat_mesa_cuenta_item (id_linea_cliente)
    WHERE id_linea_cliente IS NOT NULL;

CREATE TABLE public.app_dat_mesa_v1_idempotencia (
    client_uuid uuid PRIMARY KEY,
    tipo text NOT NULL,
    uuid_usuario uuid NOT NULL,
    id_tienda bigint NOT NULL,
    id_cuenta bigint,
    id_item bigint,
    id_operacion bigint,
    solicitud jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

ALTER TABLE public.app_dat_mesa_v1_idempotencia ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.app_dat_mesa_v1_idempotencia FORCE ROW LEVEL SECURITY;

CREATE POLICY app_dat_mesa_v1_idempotencia_select
    ON public.app_dat_mesa_v1_idempotencia
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id_tienda));

CREATE POLICY app_dat_mesa_v1_idempotencia_sin_escritura
    ON public.app_dat_mesa_v1_idempotencia
    FOR ALL TO authenticated
    USING (false)
    WITH CHECK (false);

CREATE TABLE public.app_dat_mesa_linea_v1_historial (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    id_tienda bigint NOT NULL,
    id_cuenta bigint NOT NULL,
    id_item bigint NOT NULL,
    id_linea_cliente uuid NOT NULL,
    moneda_venta text NOT NULL,
    importe_neto_nativo numeric NOT NULL,
    snapshot_precio jsonb NOT NULL,
    motivo text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

ALTER TABLE public.app_dat_mesa_linea_v1_historial ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.app_dat_mesa_linea_v1_historial FORCE ROW LEVEL SECURITY;

CREATE POLICY app_dat_mesa_linea_v1_historial_select
    ON public.app_dat_mesa_linea_v1_historial
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id_tienda));

CREATE POLICY app_dat_mesa_linea_v1_historial_sin_escritura
    ON public.app_dat_mesa_linea_v1_historial
    FOR ALL TO authenticated
    USING (false)
    WITH CHECK (false);

-- ============================================================================
-- R21: app_dat_obligacion_linea_v1 + funciones CxC v1
-- ============================================================================

CREATE TABLE public.app_dat_obligacion_linea_v1 (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    id_tienda bigint NOT NULL,
    id_cliente bigint,
    id_operacion bigint NOT NULL,
    id_linea_cliente uuid NOT NULL,
    moneda text NOT NULL,
    monto_nativo numeric NOT NULL,
    saldo_nativo numeric NOT NULL,
    id_medio_pago smallint,
    version_monetaria text NOT NULL DEFAULT 'producto-v1',
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT m01_obligacion_moneda CHECK (moneda IN ('CUP', 'USD')),
    CONSTRAINT m01_obligacion_version CHECK (version_monetaria = 'producto-v1'),
    CONSTRAINT m01_obligacion_saldo CHECK (saldo_nativo >= 0 AND saldo_nativo <= monto_nativo)
);

CREATE UNIQUE INDEX m01_obligacion_linea
    ON public.app_dat_obligacion_linea_v1 (id_linea_cliente);

ALTER TABLE public.app_dat_obligacion_linea_v1 ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.app_dat_obligacion_linea_v1 FORCE ROW LEVEL SECURITY;

CREATE POLICY app_dat_obligacion_linea_v1_select
    ON public.app_dat_obligacion_linea_v1
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id_tienda));

CREATE POLICY app_dat_obligacion_linea_v1_sin_escritura
    ON public.app_dat_obligacion_linea_v1
    FOR ALL TO authenticated
    USING (false)
    WITH CHECK (false);

CREATE FUNCTION public.fn_m01_cxc_registrar_v1(p_solicitud jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_tienda bigint;
    v_flag boolean;
    v_id bigint;
BEGIN
    IF v_actor IS NULL OR p_solicitud->>'version_monetaria' IS DISTINCT FROM 'producto-v1' THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_tienda := (p_solicitud->>'id_tienda')::bigint;
    IF public.fn_config_tienda_puede_leer(v_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    SELECT permitir_moneda_por_producto INTO v_flag
    FROM public.app_dat_configuracion_tienda
    WHERE id_tienda = v_tienda;
    IF v_flag IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Activacion de moneda por producto no autorizada' USING ERRCODE = '42501';
    END IF;
    IF p_solicitud->>'moneda' NOT IN ('CUP', 'USD') THEN
        RAISE EXCEPTION 'UNSUPPORTED_CURRENCY' USING ERRCODE = '22023';
    END IF;
    INSERT INTO public.app_dat_obligacion_linea_v1 (
        id_tienda, id_cliente, id_operacion, id_linea_cliente,
        moneda, monto_nativo, saldo_nativo
    ) VALUES (
        v_tienda,
        NULLIF(p_solicitud->>'id_cliente', '')::bigint,
        (p_solicitud->>'id_operacion')::bigint,
        (p_solicitud->>'id_linea_cliente')::uuid,
        p_solicitud->>'moneda',
        (p_solicitud->>'monto_nativo')::numeric,
        (p_solicitud->>'monto_nativo')::numeric
    ) RETURNING id INTO v_id;
    RETURN jsonb_build_object('status', 'success', 'id_obligacion', v_id);
END;
$function$;

CREATE FUNCTION public.fn_m01_cxc_saldo_v1(p_id_cliente bigint)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog
AS $function$
    SELECT COALESCE(jsonb_agg(fila.dato), '[]'::jsonb)
    FROM (
        SELECT jsonb_build_object(
            'moneda', o.moneda,
            'saldo_nativo', sum(o.saldo_nativo)
        ) AS dato
        FROM public.app_dat_obligacion_linea_v1 o
        WHERE o.id_cliente = p_id_cliente
          AND o.version_monetaria = 'producto-v1'
        GROUP BY o.moneda
    ) fila;
$function$;

CREATE FUNCTION public.fn_m01_cxc_liquidar_v1(p_solicitud jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_fila public.app_dat_obligacion_linea_v1%ROWTYPE;
    v_monto numeric;
    v_medio smallint;
BEGIN
    IF v_actor IS NULL OR p_solicitud->>'version_monetaria' IS DISTINCT FROM 'producto-v1' THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_monto := (p_solicitud->>'monto_nativo')::numeric;
    v_medio := (p_solicitud->>'id_medio_pago')::smallint;
    SELECT * INTO v_fila
    FROM public.app_dat_obligacion_linea_v1
    WHERE id_linea_cliente = (p_solicitud->>'id_linea_cliente')::uuid
    FOR UPDATE;
    IF NOT FOUND OR v_monto IS NULL OR v_monto <= 0 THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_config_tienda_puede_leer(v_fila.id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF p_solicitud->>'moneda' IS DISTINCT FROM v_fila.moneda THEN
        RAISE EXCEPTION 'MONEDA_DISTINTA' USING ERRCODE = '23514';
    END IF;
    IF v_fila.id_medio_pago IS NOT NULL AND v_fila.id_medio_pago IS DISTINCT FROM v_medio THEN
        RAISE EXCEPTION 'MEDIO_DISTINTO' USING ERRCODE = '23514';
    END IF;
    IF v_monto > v_fila.saldo_nativo THEN
        RAISE EXCEPTION 'EXCEDE_SALDO' USING ERRCODE = '23514';
    END IF;
    UPDATE public.app_dat_obligacion_linea_v1
    SET saldo_nativo = saldo_nativo - v_monto,
        id_medio_pago = COALESCE(id_medio_pago, v_medio)
    WHERE id = v_fila.id;
    RETURN jsonb_build_object(
        'status', 'success',
        'moneda', v_fila.moneda,
        'saldo_nativo', v_fila.saldo_nativo - v_monto
    );
END;
$function$;

-- ============================================================================
-- Mesa v1: definiciones vivas de newa (enrutado r24 + lock_timeout incluidos)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_m01_pedir_item_mesa_v1(p_solicitud jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
 SET lock_timeout TO '3s'
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_uuid uuid;
    v_cuenta record;
    v_flag boolean;
    v_calc jsonb;
    v_origen jsonb;
    v_stock jsonb;
    v_comanda jsonb;
    v_item bigint;
    v_base numeric;
    v_presentacion bigint;
    v_existente record;
    v_cocina bigint;
    v_movido boolean := false;
    v_estado smallint;
    v_comanda_item bigint;
BEGIN
    IF v_actor IS NULL OR p_solicitud->>'version_monetaria' IS DISTINCT FROM 'producto-v1' THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_uuid := (p_solicitud->>'client_uuid')::uuid;
    SELECT * INTO v_cuenta
    FROM public.app_dat_mesa_cuenta_abierta
    WHERE id = (p_solicitud->>'id_cuenta')::bigint
      AND estado = 1;
    IF v_uuid IS NULL OR NOT FOUND THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_config_tienda_puede_leer(v_cuenta.id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    SELECT c.permitir_moneda_por_producto INTO v_flag
    FROM public.app_dat_configuracion_tienda c
    WHERE c.id_tienda = v_cuenta.id_tienda;
    IF v_flag IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Activacion de moneda por producto no autorizada' USING ERRCODE = '42501';
    END IF;
    PERFORM public.fn_m01_validar_constancia_politica(
        (p_solicitud->>'id_constancia')::bigint,
        v_cuenta.id_tienda,
        p_solicitud->>'dispositivo',
        (p_solicitud->>'id_revision')::bigint,
        p_solicitud->'huella'
    );
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uuid::text, 0));
    SELECT * INTO v_existente
    FROM public.app_dat_mesa_v1_idempotencia
    WHERE client_uuid = v_uuid;
    IF FOUND THEN
        IF v_existente.tipo IS DISTINCT FROM 'pedido_mesa_v1'
           OR v_existente.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existente.solicitud IS DISTINCT FROM p_solicitud THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object(
            'status', 'success', 'idempotent', true,
            'id_item', v_existente.id_item, 'id_cuenta', v_existente.id_cuenta,
            'origen', 'barra', 'stock_movido', true, 'message', 'Pedido ya registrado'
        );
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.app_dat_mesa_cuenta_item
        WHERE id_cuenta = v_cuenta.id AND version_monetaria IS NULL
    ) THEN
        RAISE EXCEPTION 'La cuenta no puede mezclar contratos' USING ERRCODE = '23514';
    END IF;
    IF v_cuenta.id_tpv IS NULL THEN
        RAISE EXCEPTION 'La cuenta no tiene TPV' USING ERRCODE = '23514';
    END IF;
    v_origen := public.fn_resolver_origen_venta(
        (p_solicitud #>> '{linea,id_producto}')::bigint, v_cuenta.id_tpv
    );
    IF v_origen->>'status' IS DISTINCT FROM 'success' THEN
        RAISE EXCEPTION '%', COALESCE(v_origen->>'message', 'No se pudo enrutar el pedido')
            USING ERRCODE = '23514';
    END IF;
    v_calc := public.fn_m01_validar_linea_v1(p_solicitud->'linea');
    IF v_calc->>'status' IS DISTINCT FROM 'success' THEN
        RAISE EXCEPTION '%', COALESCE(v_calc->>'error_code', 'SNAPSHOT_INVALID')
            USING ERRCODE = '23514';
    END IF;
    v_presentacion := NULLIF(p_solicitud #>> '{linea,id_presentacion}', '')::bigint;
    INSERT INTO public.app_dat_mesa_cuenta_item (
        id_cuenta, id_producto, id_variante, id_opcion_variante, id_presentacion,
        id_ubicacion, cantidad, precio_unitario, id_metodo_pago, notas,
        version_monetaria, id_linea_cliente, moneda_venta, seleccion_pendiente,
        precio_unitario_nativo, descuento_manual_unitario_nativo, importe_neto_nativo,
        tasa_cambio_cup, importe_neto_cup_equivalente, snapshot_precio, snapshot_tasa,
        snapshot_ajustes, stock_movido
    ) VALUES (
        v_cuenta.id,
        (p_solicitud #>> '{linea,id_producto}')::bigint,
        NULLIF(p_solicitud #>> '{linea,id_variante}', '')::bigint,
        NULLIF(p_solicitud #>> '{linea,id_opcion_variante}', '')::bigint,
        v_presentacion,
        NULLIF(p_solicitud #>> '{linea,id_ubicacion}', '')::bigint,
        (p_solicitud #>> '{linea,cantidad}')::numeric,
        CASE WHEN p_solicitud #>> '{linea,moneda_venta}' = 'CUP'
             THEN (v_calc->>'unit_net')::numeric
             ELSE (v_calc->>'cup_net')::numeric / (p_solicitud #>> '{linea,cantidad}')::numeric
        END,
        CASE WHEN p_solicitud #>> '{linea,seleccion_cobro,tipo}' = 'pendiente' THEN NULL
             ELSE (p_solicitud #>> '{linea,seleccion_cobro,id_medio_pago}')::bigint END,
        p_solicitud #>> '{linea,notas}',
        'producto-v1', v_uuid, p_solicitud #>> '{linea,moneda_venta}',
        p_solicitud #>> '{linea,seleccion_cobro,tipo}' = 'pendiente',
        (v_calc->>'unit_net')::numeric,
        COALESCE(NULLIF(p_solicitud #>> '{linea,descuento_manual_unitario_nativo}', '')::numeric, 0),
        (v_calc->>'line_net')::numeric,
        (v_calc->>'rate_cup')::numeric,
        (v_calc->>'cup_net')::numeric,
        p_solicitud #> '{linea,snapshot_precio}',
        p_solicitud #> '{linea,snapshot_tasa}',
        COALESCE(p_solicitud #> '{linea,snapshot_ajustes_automaticos}', '[]'::jsonb),
        false
    ) RETURNING id INTO v_item;

    UPDATE public.app_dat_mesa_cuenta_abierta
    SET version_monetaria = 'producto-v1',
        id_revision_politica = (p_solicitud->>'id_revision')::bigint,
        id_constancia_politica = (p_solicitud->>'id_constancia')::bigint
    WHERE id = v_cuenta.id;

    v_base := CASE
        WHEN v_presentacion IS NULL THEN (p_solicitud #>> '{linea,cantidad}')::numeric
        ELSE public.fn_cantidad_en_base(v_presentacion, (p_solicitud #>> '{linea,cantidad}')::numeric)
    END;
    v_stock := public.fn_descontar_venta_enrutada_v2(
        (p_solicitud #>> '{linea,id_producto}')::bigint,
        v_base, v_cuenta.id_tpv, NULL, 4, false
    ,
        p_ruta := v_origen);
    IF v_stock->>'status' IS DISTINCT FROM 'success' THEN
        RAISE EXCEPTION 'No se pudo mover el inventario de la linea' USING ERRCODE = '23514';
    END IF;
    v_movido := v_stock->>'descontado' = 'true';
    v_cocina := NULLIF(v_origen->>'id_cocina', '')::bigint;
    IF v_origen->>'origen' = 'cocina_al_pedido' AND v_cocina IS NOT NULL THEN
        v_comanda := public.fn_disparar_comanda(
            v_cocina,
            (p_solicitud #>> '{linea,id_producto}')::bigint,
            (p_solicitud #>> '{linea,cantidad}')::numeric,
            v_cuenta.id, v_item, v_cuenta.id_tpv, v_actor,
            p_solicitud #>> '{linea,notas}', v_stock
        );
        IF v_comanda->>'status' IS DISTINCT FROM 'success' THEN
            RAISE EXCEPTION 'No se pudo abrir la comanda' USING ERRCODE = '23514';
        END IF;
        v_comanda_item := NULLIF(v_comanda->>'id_comanda_item', '')::bigint;
        v_estado := 1;
    ELSIF v_origen->>'origen' = 'cocina_por_tanda' THEN
        v_estado := 4;
    END IF;
    UPDATE public.app_dat_mesa_cuenta_item
    SET stock_movido = v_movido,
        origen_stock = CASE v_origen->>'origen'
            WHEN 'cocina_por_tanda' THEN 'tanda'
            WHEN 'cocina_al_pedido' THEN 'al_pedido'
            WHEN 'servicio' THEN 'servicio'
            ELSE 'tpv' END,
        id_cocina = v_cocina,
        id_comanda_item = v_comanda_item,
        estado_servicio = v_estado
    WHERE id = v_item;

    INSERT INTO public.app_dat_mesa_v1_idempotencia
        (client_uuid, tipo, uuid_usuario, id_tienda, id_cuenta, id_item, solicitud)
    VALUES
        (v_uuid, 'pedido_mesa_v1', v_actor, v_cuenta.id_tienda, v_cuenta.id, v_item, p_solicitud);

    RETURN jsonb_build_object(
        'status', 'success', 'idempotent', false,
        'id_item', v_item, 'id_cuenta', v_cuenta.id,
        'origen', v_origen->>'origen',
        'origen_stock', CASE v_origen->>'origen'
            WHEN 'cocina_por_tanda' THEN 'tanda'
            WHEN 'cocina_al_pedido' THEN 'al_pedido'
            WHEN 'servicio' THEN 'servicio'
            ELSE 'tpv' END,
        'id_cocina', v_cocina,
        'stock_movido', v_movido,
        'id_comanda', NULLIF(v_comanda->>'id_comanda', '')::bigint,
        'id_comanda_item', v_comanda_item,
        'estado_servicio', v_estado,
        'message', 'Pedido registrado'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.fn_m01_cancelar_item_mesa_v1(p_solicitud jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_uuid uuid;
    v_item record;
    v_tienda bigint;
    v_existente record;
    v_flag boolean;
    v_cancel jsonb;
BEGIN
    IF v_actor IS NULL OR p_solicitud->>'version_monetaria' IS DISTINCT FROM 'producto-v1' THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_uuid := (p_solicitud->>'client_uuid')::uuid;
    SELECT i.*, c.id_tienda INTO v_item
    FROM public.app_dat_mesa_cuenta_item i
    JOIN public.app_dat_mesa_cuenta_abierta c ON c.id = i.id_cuenta
    WHERE i.id = (p_solicitud->>'id_item')::bigint
      AND i.version_monetaria = 'producto-v1';
    IF v_uuid IS NULL OR NOT FOUND THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_tienda := v_item.id_tienda;
    IF public.fn_config_tienda_puede_leer(v_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    SELECT c.permitir_moneda_por_producto INTO v_flag
    FROM public.app_dat_configuracion_tienda c
    WHERE c.id_tienda = v_tienda;
    IF v_flag IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Activacion de moneda por producto no autorizada' USING ERRCODE = '42501';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uuid::text, 0));
    SELECT * INTO v_existente FROM public.app_dat_mesa_v1_idempotencia WHERE client_uuid = v_uuid;
    IF FOUND THEN
        IF v_existente.solicitud IS DISTINCT FROM p_solicitud
           OR v_existente.uuid_usuario IS DISTINCT FROM v_actor THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object(
            'status', 'success', 'idempotent', true,
            'id_item', (p_solicitud->>'id_item')::bigint,
            'stock_devuelto', true, 'message', 'Cancelacion ya registrada'
        );
    END IF;
    INSERT INTO public.app_dat_mesa_linea_v1_historial (
        id_tienda, id_cuenta, id_item, id_linea_cliente, moneda_venta,
        importe_neto_nativo, snapshot_precio, motivo
    ) VALUES (
        v_tienda, v_item.id_cuenta, v_item.id, v_item.id_linea_cliente, v_item.moneda_venta,
        v_item.importe_neto_nativo, v_item.snapshot_precio, p_solicitud->>'motivo'
    );
    IF v_item.stock_movido IS TRUE THEN
        v_cancel := public.fn_cancelar_item_pedido_v2(v_item.id, p_solicitud->>'motivo');
        IF v_cancel->>'status' IS DISTINCT FROM 'success' THEN
            RAISE EXCEPTION '%', COALESCE(v_cancel->>'message', 'No se pudo devolver el inventario')
                USING ERRCODE = '23514';
        END IF;
    ELSE
        UPDATE public.app_dat_mesa_cuenta_item
        SET estado_servicio = 5
        WHERE id = v_item.id;
    END IF;
    INSERT INTO public.app_dat_mesa_v1_idempotencia
        (client_uuid, tipo, uuid_usuario, id_tienda, id_cuenta, id_item, solicitud)
    VALUES
        (v_uuid, 'cancelar_mesa_v1', v_actor, v_tienda, v_item.id_cuenta, v_item.id, p_solicitud);
    RETURN jsonb_build_object(
        'status', 'success', 'idempotent', false,
        'id_item', v_item.id, 'stock_devuelto', v_item.stock_movido,
        'ya_servido', false, 'es_merma', false, 'comanda_cancelada', false,
        'message', 'Linea cancelada'
    );
END;
$function$;

-- ENMIENDA r20 aplicada: app_dat_operaciones.uuid recibe v_actor (FK a
-- auth.users), no v_uuid (clave de idempotencia del cliente).
CREATE OR REPLACE FUNCTION public.fn_m01_finalizar_cuenta_v1(p_solicitud jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
 SET lock_timeout TO '3s'
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_uuid uuid;
    v_pago uuid;
    v_cuenta record;
    v_item record;
    v_flag boolean;
    v_existente record;
    v_operacion bigint;
    v_calc jsonb;
    v_linea jsonb;
    v_pagos jsonb := '[]'::jsonb;
    v_base numeric;
    v_stock jsonb;
BEGIN
    IF v_actor IS NULL OR p_solicitud->>'version_monetaria' IS DISTINCT FROM 'producto-v1' THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_uuid := (p_solicitud->>'client_uuid')::uuid;
    v_pago := (p_solicitud->>'client_uuid_pago')::uuid;
    SELECT * INTO v_cuenta
    FROM public.app_dat_mesa_cuenta_abierta
    WHERE id = (p_solicitud->>'id_cuenta')::bigint
      AND version_monetaria = 'producto-v1'
      AND estado = 1;
    IF v_uuid IS NULL OR v_pago IS NULL OR NOT FOUND THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_config_tienda_puede_leer(v_cuenta.id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    SELECT permitir_moneda_por_producto INTO v_flag
    FROM public.app_dat_configuracion_tienda
    WHERE id_tienda = v_cuenta.id_tienda;
    IF v_flag IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Activacion de moneda por producto no autorizada' USING ERRCODE = '42501';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uuid::text, 0));
    SELECT * INTO v_existente
    FROM public.app_dat_mesa_v1_idempotencia
    WHERE client_uuid = v_uuid;
    IF FOUND THEN
        IF v_existente.tipo IS DISTINCT FROM 'cierre_mesa_v1'
           OR v_existente.solicitud IS DISTINCT FROM p_solicitud THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object(
            'status', 'success', 'idempotent', true,
            'id_operacion', v_existente.id_operacion, 'id_cuenta', v_cuenta.id
        );
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.app_dat_mesa_cuenta_item
        WHERE id_cuenta = v_cuenta.id AND version_monetaria IS NULL
          AND COALESCE(estado_servicio, 0) IS DISTINCT FROM 5
    ) THEN
        RAISE EXCEPTION 'La cuenta no puede mezclar contratos' USING ERRCODE = '23514';
    END IF;

    PERFORM pg_catalog.set_config('app.m01_venta_v1_interna', 'yes', true);
    INSERT INTO public.app_dat_operaciones (id_tipo_operacion, uuid, id_tienda)
    VALUES (2, v_actor, v_cuenta.id_tienda)
    RETURNING id INTO v_operacion;
    INSERT INTO public.app_dat_operacion_venta (
        id_operacion, id_tpv, es_pagada, version_monetaria,
        id_revision_politica, id_constancia_politica
    ) VALUES (
        v_operacion, v_cuenta.id_tpv, false, 'producto-v1',
        v_cuenta.id_revision_politica, v_cuenta.id_constancia_politica
    );

    FOR v_item IN
        SELECT * FROM public.app_dat_mesa_cuenta_item
        WHERE id_cuenta = v_cuenta.id
          AND version_monetaria = 'producto-v1'
          AND COALESCE(estado_servicio, 0) IS DISTINCT FROM 5
    LOOP
        v_linea := jsonb_build_object(
            'cantidad', v_item.cantidad::text,
            'moneda_venta', v_item.moneda_venta,
            'descuento_manual_unitario_nativo', COALESCE(v_item.descuento_manual_unitario_nativo, 0)::text,
            'snapshot_precio', v_item.snapshot_precio,
            'snapshot_tasa', v_item.snapshot_tasa,
            'snapshot_ajustes_automaticos', COALESCE(v_item.snapshot_ajustes, '[]'::jsonb),
            'importe_neto_nativo', v_item.importe_neto_nativo::text
        );
        v_calc := public.fn_m01_validar_linea_v1(v_linea);
        IF v_calc->>'status' IS DISTINCT FROM 'success' THEN
            RAISE EXCEPTION '%', COALESCE(v_calc->>'error_code', 'SNAPSHOT_INVALID')
                USING ERRCODE = '23514';
        END IF;
        INSERT INTO public.app_dat_extraccion_productos (
            id_operacion, id_producto, id_variante, id_opcion_variante,
            id_ubicacion, id_presentacion, cantidad,
            precio_unitario, importe, importe_real,
            version_monetaria, id_linea_cliente, moneda_venta,
            id_medio_pago_seleccionado, seleccion_pendiente,
            precio_unitario_nativo, descuento_manual_unitario_nativo,
            precio_unitario_neto_nativo, importe_bruto_nativo, importe_neto_nativo,
            tasa_cambio_cup, importe_bruto_cup_equivalente, importe_neto_cup_equivalente,
            snapshot_precio, snapshot_descuentos, snapshot_tasa
        ) VALUES (
            v_operacion, v_item.id_producto, v_item.id_variante, v_item.id_opcion_variante,
            v_item.id_ubicacion, v_item.id_presentacion, v_item.cantidad,
            CASE WHEN v_item.moneda_venta = 'CUP'
                 THEN (v_calc->>'unit_before_manual')::numeric ELSE NULL END,
            round((v_calc->>'subtotal_before_manual')::numeric * (v_calc->>'rate_cup')::numeric, 2),
            (v_calc->>'cup_net')::numeric,
            'producto-v1', v_item.id_linea_cliente, v_item.moneda_venta,
            CASE WHEN v_item.seleccion_pendiente THEN NULL ELSE v_item.id_metodo_pago END,
            COALESCE(v_item.seleccion_pendiente, false),
            (v_item.snapshot_precio->>'valor_publicado')::numeric,
            v_item.descuento_manual_unitario_nativo,
            (v_calc->>'unit_net')::numeric,
            (v_calc->>'line_gross')::numeric,
            (v_calc->>'line_net')::numeric,
            (v_calc->>'rate_cup')::numeric,
            round((v_calc->>'line_gross')::numeric * (v_calc->>'rate_cup')::numeric, 2),
            (v_calc->>'cup_net')::numeric,
            v_item.snapshot_precio,
            jsonb_build_object(
                'automaticos', COALESCE(v_item.snapshot_ajustes, '[]'::jsonb),
                'manual_unitario', COALESCE(v_item.descuento_manual_unitario_nativo, 0)
            ),
            v_item.snapshot_tasa
        );
        IF v_item.stock_movido IS NOT TRUE THEN
            v_base := CASE
                WHEN v_item.id_presentacion IS NULL THEN v_item.cantidad
                ELSE public.fn_cantidad_en_base(v_item.id_presentacion, v_item.cantidad)
            END;
            v_stock := public.fn_descontar_venta_enrutada_v2(
                v_item.id_producto, v_base, v_cuenta.id_tpv, NULL, 4, false
            );
            IF v_stock->>'status' IS DISTINCT FROM 'success' THEN
                RAISE EXCEPTION 'No se pudo mover el inventario de la linea' USING ERRCODE = '23514';
            END IF;
        END IF;
        IF COALESCE(v_item.seleccion_pendiente, false) IS FALSE
           AND v_item.importe_neto_nativo > 0
           AND v_item.id_metodo_pago IS NOT NULL THEN
            v_pagos := v_pagos || jsonb_build_array(jsonb_build_object(
                'monto_nativo', v_item.importe_neto_nativo::text,
                'moneda', v_item.moneda_venta,
                'id_medio_pago', v_item.id_metodo_pago,
                'aplicaciones', jsonb_build_array(jsonb_build_object(
                    'id_linea_cliente', v_item.id_linea_cliente,
                    'monto_nativo', v_item.importe_neto_nativo::text
                ))
            ));
        ELSIF COALESCE(v_item.seleccion_pendiente, false)
           AND v_item.importe_neto_nativo > 0
           AND to_regprocedure('public.fn_m01_cxc_registrar_v1(jsonb)') IS NOT NULL THEN
            PERFORM public.fn_m01_cxc_registrar_v1(jsonb_build_object(
                'version_monetaria', 'producto-v1',
                'id_tienda', v_cuenta.id_tienda,
                'id_cliente', NULLIF(p_solicitud->>'id_cliente', '')::bigint,
                'id_operacion', v_operacion,
                'id_linea_cliente', v_item.id_linea_cliente,
                'moneda', v_item.moneda_venta,
                'monto_nativo', v_item.importe_neto_nativo
            ));
        END IF;
    END LOOP;

    IF jsonb_array_length(v_pagos) > 0 THEN
        PERFORM public.fn_m01_registrar_pagos_v1(jsonb_build_object(
            'version_monetaria', 'producto-v1',
            'client_uuid', v_pago,
            'client_uuid_venta', v_uuid,
            'pagos', v_pagos
        ));
    END IF;

    UPDATE public.app_dat_mesa_cuenta_abierta
    SET estado = 2, id_operacion_venta = v_operacion, closed_at = pg_catalog.now()
    WHERE id = v_cuenta.id;

    INSERT INTO public.app_dat_mesa_v1_idempotencia
        (client_uuid, tipo, uuid_usuario, id_tienda, id_cuenta, id_operacion, solicitud)
    VALUES
        (v_uuid, 'cierre_mesa_v1', v_actor, v_cuenta.id_tienda, v_cuenta.id, v_operacion, p_solicitud);

    RETURN jsonb_build_object(
        'status', 'success', 'idempotent', false,
        'id_operacion', v_operacion, 'id_cuenta', v_cuenta.id
    );
END;
$function$;

-- ============================================================================
-- GRANT/REVOKE de las funciones nuevas (espejo de newa)
-- ============================================================================

REVOKE ALL ON FUNCTION public.fn_m01_cxc_registrar_v1(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_m01_cxc_saldo_v1(bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_m01_cxc_liquidar_v1(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_m01_pedir_item_mesa_v1(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_m01_cancelar_item_mesa_v1(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_m01_finalizar_cuenta_v1(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_cxc_registrar_v1(jsonb) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_cxc_saldo_v1(bigint) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_cxc_liquidar_v1(jsonb) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_pedir_item_mesa_v1(jsonb) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_cancelar_item_mesa_v1(jsonb) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_finalizar_cuenta_v1(jsonb) TO authenticated, service_role;

-- ============================================================================
-- Verificacion: 3 tablas nuevas + columnas + 6 funciones
-- ============================================================================

SELECT 'tabla' AS tipo, c.relname AS obj,
       CASE WHEN c.relrowsecurity THEN 'RLS on' ELSE 'RLS OFF' END AS rls
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN ('app_dat_mesa_v1_idempotencia', 'app_dat_mesa_linea_v1_historial',
                    'app_dat_obligacion_linea_v1')
UNION ALL
SELECT 'columna', table_name || '.' || column_name, ''
FROM information_schema.columns
WHERE table_schema = 'public'
  AND ((table_name = 'app_dat_mesa_cuenta_item' AND column_name IN
        ('version_monetaria','id_linea_cliente','moneda_venta','importe_neto_nativo','snapshot_precio'))
   OR (table_name = 'app_dat_mesa_cuenta_abierta' AND column_name = 'version_monetaria'))
UNION ALL
SELECT 'funcion', p.proname, ''
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN ('fn_m01_pedir_item_mesa_v1','fn_m01_cancelar_item_mesa_v1',
                    'fn_m01_finalizar_cuenta_v1','fn_m01_cxc_registrar_v1',
                    'fn_m01_cxc_saldo_v1','fn_m01_cxc_liquidar_v1')
ORDER BY 1, 2;

COMMIT;
