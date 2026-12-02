BEGIN;

SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
    IF to_regprocedure('public.fn_m01_validar_linea_v1(jsonb)') IS NULL
       OR to_regclass('public.app_dat_pago_aplicacion') IS NULL
       OR to_regclass('public.app_dat_politica_moneda_revision') IS NULL
       OR to_regclass('public.app_dat_ajuste_linea_v1') IS NULL
       OR to_regprocedure('public.fn_descontar_venta_enrutada_v2(bigint,numeric,bigint,bigint,integer,boolean,jsonb)') IS NULL
       OR to_regprocedure('public.fn_ejecutar_entrega_fisica_v3(bigint,bigint,bigint,numeric,integer,bigint,bigint,bigint,bigint,uuid,text)') IS NULL
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = 'app_dat_operacion_offline_idempotencia'
              AND column_name = 'm01_solicitud') THEN
        RAISE EXCEPTION 'Falta completar el contrato M01 nativo antes de instalar la edicion';
    END IF;
    IF to_regprocedure('public.fn_m01_editar_orden_pendiente_v1(jsonb)') IS NOT NULL THEN
        RAISE EXCEPTION 'La RPC de edicion ya existe: comparar su definicion antes de continuar';
    END IF;
END;
$preflight$;

DO $cerrojo_cobro$
DECLARE
    v_src text;
    v_def text;
    v_anchor text := 'PERFORM pg_catalog.set_config(''app.m01_venta_v1_interna'', ''yes'', true);';
BEGIN
    SELECT p.prosrc, pg_get_functiondef(p.oid) INTO STRICT v_src, v_def
    FROM pg_proc p WHERE p.oid = 'public.fn_m01_registrar_pagos_v1(jsonb)'::regprocedure;
    IF md5(v_src) IS DISTINCT FROM 'aae89bcd39be23d9f9ac0b5beeb9e4fe'
       OR (length(v_src) - length(replace(v_src,v_anchor,''))) / length(v_anchor) <> 1 THEN
        RAISE EXCEPTION 'El cobro v1 difiere del cuerpo revisado en newa; revisar antes de instalar la edicion';
    END IF;
    EXECUTE replace(v_def, v_anchor,
        'PERFORM 1 FROM public.app_dat_operaciones WHERE id = v_operacion FOR UPDATE;' || E'\n    ' || v_anchor);
END;
$cerrojo_cobro$;

CREATE FUNCTION public.fn_m01_restituir_stock_edicion_v1(
    p_extraccion bigint, p_cantidad_anterior numeric, p_cantidad_nueva numeric
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
SET lock_timeout = '3s'
AS $function$
DECLARE
    v_mov record;
    v_saldo public.app_dat_inventario_productos%ROWTYPE;
    v_devolucion numeric;
    v_movimientos integer := 0;
BEGIN
    IF p_cantidad_anterior <= 0 OR p_cantidad_nueva < 0
       OR p_cantidad_nueva >= p_cantidad_anterior THEN
        RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
    END IF;
    FOR v_mov IN
        SELECT i.id_producto, i.id_variante, i.id_opcion_variante, i.id_ubicacion,
               i.id_presentacion, i.id_lote,
               sum(i.cantidad_inicial - i.cantidad_final) AS consumido
        FROM public.app_dat_inventario_productos i
        WHERE i.id_extraccion = p_extraccion
        GROUP BY i.id_producto, i.id_variante, i.id_opcion_variante, i.id_ubicacion,
                 i.id_presentacion, i.id_lote
        HAVING sum(i.cantidad_inicial - i.cantidad_final) <> 0
        ORDER BY i.id_producto, i.id_ubicacion, i.id_variante, i.id_opcion_variante,
                 i.id_presentacion, i.id_lote
    LOOP
        PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
            format('%s|%s|%s|%s', v_mov.id_producto, v_mov.id_ubicacion,
                COALESCE(v_mov.id_variante, 0), COALESCE(v_mov.id_opcion_variante, 0)), 0));
        PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
            format('entrega_lotes|%s|%s', v_mov.id_producto, v_mov.id_ubicacion), 0));
        SELECT * INTO v_saldo
        FROM public.app_dat_inventario_productos i
        WHERE i.id_producto = v_mov.id_producto AND i.cantidad_final IS NOT NULL
          AND COALESCE(i.id_variante,0) = COALESCE(v_mov.id_variante,0)
          AND COALESCE(i.id_opcion_variante,0) = COALESCE(v_mov.id_opcion_variante,0)
          AND COALESCE(i.id_ubicacion,0) = COALESCE(v_mov.id_ubicacion,0)
          AND COALESCE(i.id_presentacion,0) = COALESCE(v_mov.id_presentacion,0)
          AND COALESCE(i.id_lote,0) = COALESCE(v_mov.id_lote,0)
        ORDER BY i.id DESC LIMIT 1 FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Falta la traza de inventario de la linea' USING ERRCODE = '23514';
        END IF;
        v_devolucion := v_mov.consumido * (p_cantidad_anterior - p_cantidad_nueva) / p_cantidad_anterior;
        IF v_devolucion <> trunc(v_devolucion) AND NOT EXISTS (
            SELECT 1 FROM public.fn_presentaciones_producto(v_mov.id_producto) p
            WHERE p.id_presentacion IS NOT DISTINCT FROM v_mov.id_presentacion AND p.es_fraccionable
        ) THEN
            RAISE EXCEPTION 'La restitucion fraccionaria requiere una presentacion fraccionable verificable'
                USING ERRCODE = '23514';
        END IF;
        IF v_saldo.cantidad_final + v_devolucion < 0 THEN
            RAISE EXCEPTION 'El inventario convertido ya se utilizo; requiere ajuste autorizado'
                USING ERRCODE = '23514';
        END IF;
        INSERT INTO public.app_dat_inventario_productos (
            id_producto, id_variante, id_opcion_variante, id_ubicacion, id_presentacion,
            id_lote, cantidad_inicial, cantidad_final, sku_producto, sku_ubicacion,
            origen_cambio, id_extraccion
        ) VALUES (
            v_mov.id_producto, v_mov.id_variante, v_mov.id_opcion_variante, v_mov.id_ubicacion,
            v_mov.id_presentacion, v_mov.id_lote, v_saldo.cantidad_final,
            v_saldo.cantidad_final + v_devolucion, v_saldo.sku_producto, v_saldo.sku_ubicacion,
            4, p_extraccion
        );
        v_movimientos := v_movimientos + 1;
    END LOOP;
    IF v_movimientos = 0 AND EXISTS (
        SELECT 1 FROM public.app_dat_extraccion_productos e
        JOIN public.app_dat_producto p ON p.id = e.id_producto
        WHERE e.id = p_extraccion AND p.es_servicio IS DISTINCT FROM true
    ) THEN
        RAISE EXCEPTION 'No se puede devolver inventario sin su traza original' USING ERRCODE = '23514';
    END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_m01_restituir_stock_edicion_v1(bigint,numeric,numeric)
    FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.fn_m01_editar_orden_pendiente_v1(p_solicitud jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
SET lock_timeout = '3s'
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_accion text := p_solicitud->>'accion';
    v_operacion bigint;
    v_tienda bigint;
    v_tpv bigint;
    v_revision bigint;
    v_version text;
    v_monedas jsonb;
    v_uuid uuid;
    v_existente public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_op jsonb;
    v_payload jsonb;
    v_seleccion jsonb;
    v_calc jsonb;
    v_linea public.app_dat_extraccion_productos%ROWTYPE;
    v_id bigint;
    v_presentacion bigint;
    v_cantidad numeric;
    v_anterior numeric;
    v_base numeric;
    v_pagado numeric;
    v_stock jsonb;
    v_ruta jsonb;
    v_mesa bigint;
    v_ids bigint[] := ARRAY[]::bigint[];
    v_pago_interno text;
    v_saldo jsonb;
    v_idempotente boolean := false;
BEGIN
    IF v_actor IS NULL OR p_solicitud->>'version_monetaria' IS DISTINCT FROM 'producto-v1'
       OR v_accion IS NULL OR v_accion NOT IN ('contexto', 'editar') THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF v_accion = 'editar' THEN
        v_uuid := (p_solicitud->>'client_uuid')::uuid;
        IF v_uuid IS NULL THEN RAISE EXCEPTION 'Falta la clave de edicion' USING ERRCODE = '22023'; END IF;
        PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uuid::text, 0));
    END IF;
    v_operacion := (p_solicitud->>'id_operacion')::bigint;
    IF v_operacion IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    SELECT o.id_tienda, v.id_tpv, v.version_monetaria, v.id_revision_politica, v.id_mesa
      INTO v_tienda, v_tpv, v_version, v_revision, v_mesa
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta v ON v.id_operacion = o.id
    WHERE o.id = v_operacion
    FOR UPDATE OF o, v;
    IF NOT FOUND OR v_version IS DISTINCT FROM 'producto-v1' THEN
        RAISE EXCEPTION 'Esta edicion no convierte ordenes anteriores' USING ERRCODE = '42501';
    END IF;
    IF public.fn_config_tienda_puede_escribir(v_tienda) IS DISTINCT FROM true THEN
        IF NOT EXISTS (
            SELECT 1 FROM public.app_dat_vendedor v
            JOIN public.app_dat_trabajadores w ON w.id = v.id_trabajador
            JOIN public.app_dat_tpv t ON t.id = v.id_tpv
            JOIN public.app_dat_configuracion_tienda c ON c.id_tienda = t.id_tienda
            WHERE v.uuid = v_actor AND w.uuid = v_actor AND w.deleted_at IS NULL
              AND v.id_tpv = v_tpv AND t.id_tienda = v_tienda AND w.id_tienda = v_tienda
              AND c.allow_seller_make_order_modifications IS TRUE
        ) THEN
            RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
        END IF;
    END IF;
    IF v_mesa IS NOT NULL THEN
        RAISE EXCEPTION 'Edita esta venta desde su cuenta de mesa' USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.app_dat_ajuste_linea_v1 a
               JOIN public.app_dat_extraccion_productos e ON e.id = a.id_extraccion
               WHERE e.id_operacion = v_operacion) THEN
        RAISE EXCEPTION 'La orden tiene ajustes registrados; requiere revision' USING ERRCODE = '23514';
    END IF;
    SELECT CASE WHEN r.forzar_moneda_venta THEN jsonb_build_array(r.moneda_venta_forzada)
                ELSE r.monedas_habilitadas END INTO v_monedas
    FROM public.app_dat_politica_moneda_revision r
    WHERE r.id = v_revision AND r.id_tienda = v_tienda;
    IF v_monedas IS NULL OR jsonb_typeof(v_monedas) <> 'array' OR jsonb_array_length(v_monedas) = 0 THEN
        RAISE EXCEPTION 'Falta la politica original de la orden' USING ERRCODE = '23514';
    END IF;

    IF v_accion = 'editar' THEN
        IF jsonb_typeof(p_solicitud->'operaciones') IS DISTINCT FROM 'array'
           OR jsonb_typeof(p_solicitud->'base') IS DISTINCT FROM 'array'
           OR jsonb_array_length(p_solicitud->'operaciones') NOT BETWEEN 1 AND 100 THEN
            RAISE EXCEPTION 'Solicitud de edicion incompleta' USING ERRCODE = '22023';
        END IF;
        SELECT * INTO v_existente FROM public.app_dat_operacion_offline_idempotencia
        WHERE client_uuid = v_uuid FOR UPDATE;
        IF FOUND THEN
            IF v_existente.tipo IS DISTINCT FROM 'edicion_v1'
               OR v_existente.uuid_usuario IS DISTINCT FROM v_actor
               OR v_existente.id_operacion IS DISTINCT FROM v_operacion
               OR v_existente.m01_solicitud IS DISTINCT FROM p_solicitud THEN
                RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada' USING ERRCODE = '42501';
            END IF;
            v_idempotente := true;
        END IF;
    END IF;

    IF NOT v_idempotente AND (
        SELECT eo.estado FROM public.app_dat_estado_operacion eo
        WHERE eo.id_operacion = v_operacion ORDER BY eo.created_at DESC, eo.id DESC LIMIT 1
    ) IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'Solo se editan ordenes pendientes' USING ERRCODE = '23514';
    END IF;

    IF v_accion = 'editar' AND NOT v_idempotente THEN
        IF (SELECT count(*) FROM public.app_dat_extraccion_productos e
            WHERE e.id_operacion = v_operacion AND e.cantidad > 0)
           <> jsonb_array_length(p_solicitud->'base')
           OR (SELECT count(DISTINCT b->>'id_extraccion')
               FROM jsonb_array_elements(p_solicitud->'base') b)
              <> jsonb_array_length(p_solicitud->'base')
           OR EXISTS (
               SELECT 1 FROM jsonb_array_elements(p_solicitud->'base') b
               LEFT JOIN public.app_dat_extraccion_productos e
                 ON e.id = (b->>'id_extraccion')::bigint AND e.id_operacion = v_operacion
               WHERE e.id IS NULL OR e.version_monetaria IS DISTINCT FROM 'producto-v1'
                  OR e.cantidad IS DISTINCT FROM (b->>'cantidad')::numeric
           ) THEN
            RAISE EXCEPTION 'La orden cambio. Recarga antes de volver a editar' USING ERRCODE = '40001';
        END IF;
        v_pago_interno := current_setting('app.m01_venta_v1_interna', true);
        PERFORM pg_catalog.set_config('app.m01_venta_v1_interna', 'yes', true);
        FOR v_op IN SELECT value FROM jsonb_array_elements(p_solicitud->'operaciones')
        LOOP
            v_anterior := 0;
            IF v_op->>'op' = 'add' THEN
                v_payload := v_op->'payload';
                v_seleccion := v_payload->'seleccion';
                v_cantidad := (v_seleccion->>'cantidad')::numeric;
                v_presentacion := NULLIF(v_payload->>'id_presentacion', '')::bigint;
                IF NOT (v_monedas ? (v_seleccion->>'moneda_venta'))
                   OR v_seleccion #>> '{seleccion_cobro,tipo}' IS DISTINCT FROM 'medio_pago'
                   OR NOT EXISTS (
                       SELECT 1 FROM public.app_dat_producto p
                       WHERE p.id = (v_seleccion->>'id_producto')::bigint
                         AND p.id_tienda = v_tienda AND p.deleted_at IS NULL
                   ) OR (v_presentacion IS NOT NULL AND NOT EXISTS (
                       SELECT 1 FROM public.app_dat_producto_presentacion pp
                       WHERE pp.id = v_presentacion AND pp.id_producto = (v_seleccion->>'id_producto')::bigint
                   )) OR NOT EXISTS (
                       SELECT 1 FROM public.app_nom_medio_pago m
                       WHERE m.id = (v_seleccion #>> '{seleccion_cobro,id_medio_pago}')::smallint
                         AND m.es_activo IS TRUE
                   ) THEN
                    RAISE EXCEPTION 'Producto, moneda o medio no autorizado' USING ERRCODE = '42501';
                END IF;
            ELSIF v_op->>'op' IN ('update', 'remove') THEN
                v_id := (v_op->>'id_extraccion')::bigint;
                IF v_id = ANY(v_ids) THEN
                    RAISE EXCEPTION 'Linea repetida en la edicion' USING ERRCODE = '22023';
                END IF;
                v_ids := array_append(v_ids, v_id);
                SELECT * INTO v_linea FROM public.app_dat_extraccion_productos e
                WHERE e.id = v_id AND e.id_operacion = v_operacion
                  AND e.version_monetaria = 'producto-v1' AND e.cantidad > 0 FOR UPDATE;
                IF NOT FOUND THEN
                    RAISE EXCEPTION 'Linea fuera de la orden' USING ERRCODE = '42501';
                END IF;
                v_anterior := v_linea.cantidad;
                v_cantidad := CASE WHEN v_op->>'op' = 'remove' THEN 0
                                   ELSE (v_op->>'nueva_cantidad')::numeric END;
                v_presentacion := v_linea.id_presentacion;
                v_seleccion := jsonb_build_object(
                    'moneda_venta', v_linea.moneda_venta, 'cantidad', v_cantidad::text,
                    'precio_unitario_nativo', v_linea.snapshot_precio->>'valor_publicado',
                    'descuento_manual_unitario_nativo', v_linea.descuento_manual_unitario_nativo::text,
                    'snapshot_precio', v_linea.snapshot_precio, 'snapshot_tasa', v_linea.snapshot_tasa,
                    'snapshot_ajustes_automaticos', COALESCE(v_linea.snapshot_descuentos->'automaticos', '[]'::jsonb)
                );
            ELSE
                RAISE EXCEPTION 'Operacion de edicion no admitida' USING ERRCODE = '22023';
            END IF;
            IF v_cantidad IS NULL OR v_cantidad < 0 OR v_cantidad::text IN ('NaN','Infinity','-Infinity')
               OR (v_op->>'op' = 'add' AND v_cantidad = 0) THEN
                RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = '22023';
            END IF;
            IF v_cantidad > 0 THEN
                v_calc := public.fn_m01_validar_linea_v1(v_seleccion);
                IF v_calc->>'status' IS DISTINCT FROM 'success' THEN
                    RAISE EXCEPTION '%', COALESCE(v_calc->>'error_code', 'SNAPSHOT_INVALID') USING ERRCODE = '23514';
                END IF;
            ELSE
                v_calc := jsonb_build_object('line_gross','0','line_net','0','cup_net','0',
                    'subtotal_before_manual','0','unit_net',v_linea.precio_unitario_neto_nativo::text);
            END IF;
            IF v_op->>'op' = 'add' THEN
                INSERT INTO public.app_dat_extraccion_productos (
                    id_operacion, id_producto, id_variante, id_opcion_variante, id_ubicacion,
                    id_presentacion, cantidad, precio_unitario, importe, importe_real,
                    sku_producto, sku_ubicacion, version_monetaria, id_linea_cliente, moneda_venta,
                    id_medio_pago_seleccionado, seleccion_pendiente, precio_unitario_nativo,
                    descuento_manual_unitario_nativo, precio_unitario_neto_nativo,
                    importe_bruto_nativo, importe_neto_nativo, tasa_cambio_cup,
                    importe_bruto_cup_equivalente, importe_neto_cup_equivalente,
                    snapshot_precio, snapshot_descuentos, snapshot_tasa
                ) VALUES (
                    v_operacion, (v_seleccion->>'id_producto')::bigint,
                    NULLIF(v_payload->>'id_variante','')::bigint, NULLIF(v_payload->>'id_opcion_variante','')::bigint,
                    NULLIF(v_payload->>'id_ubicacion','')::bigint, v_presentacion, v_cantidad,
                    CASE WHEN v_seleccion->>'moneda_venta' = 'CUP' THEN (v_calc->>'unit_before_manual')::numeric END,
                    round((v_calc->>'subtotal_before_manual')::numeric * (v_calc->>'rate_cup')::numeric, 2),
                    (v_calc->>'cup_net')::numeric, v_payload->>'sku_producto', v_payload->>'sku_ubicacion',
                    'producto-v1', (v_seleccion->>'id_linea_cliente')::uuid, v_seleccion->>'moneda_venta',
                    (v_seleccion #>> '{seleccion_cobro,id_medio_pago}')::smallint, false,
                    (v_seleccion->>'precio_unitario_nativo')::numeric,
                    (v_seleccion->>'descuento_manual_unitario_nativo')::numeric,
                    (v_calc->>'unit_net')::numeric, (v_calc->>'line_gross')::numeric,
                    (v_calc->>'line_net')::numeric, (v_calc->>'rate_cup')::numeric,
                    round((v_calc->>'line_gross')::numeric * (v_calc->>'rate_cup')::numeric,2),
                    (v_calc->>'cup_net')::numeric, v_seleccion->'snapshot_precio',
                    jsonb_build_object('automaticos', COALESCE(v_seleccion->'snapshot_ajustes_automaticos','[]'::jsonb),
                        'manual_unitario', v_seleccion->>'descuento_manual_unitario_nativo'),
                    v_seleccion->'snapshot_tasa'
                ) RETURNING * INTO v_linea;
                v_id := v_linea.id;
            ELSE
                SELECT COALESCE(sum(a.monto_nativo),0) INTO v_pagado
                FROM public.app_dat_pago_aplicacion a WHERE a.id_extraccion = v_id;
                IF v_pagado > 0 AND v_cantidad <> v_anterior THEN
                    RAISE EXCEPTION 'La linea tiene cobros aplicados. Agrega otra linea o registra una devolucion autorizada'
                        USING ERRCODE = '23514';
                END IF;
                IF v_pagado > (v_calc->>'line_net')::numeric THEN
                    RAISE EXCEPTION 'La reduccion afecta un cobro realizado. Registra su devolucion o ajuste'
                        USING ERRCODE = '23514';
                END IF;
                IF EXISTS (SELECT 1 FROM public.app_dat_ajuste_linea_v1 a WHERE a.id_extraccion = v_id) THEN
                    RAISE EXCEPTION 'La linea tiene ajustes registrados; requiere revision' USING ERRCODE = '23514';
                END IF;
                UPDATE public.app_dat_extraccion_productos SET
                    cantidad = v_cantidad,
                    importe = round((v_calc->>'subtotal_before_manual')::numeric * v_linea.tasa_cambio_cup,2),
                    importe_real = (v_calc->>'cup_net')::numeric,
                    precio_unitario_neto_nativo = (v_calc->>'unit_net')::numeric,
                    importe_bruto_nativo = (v_calc->>'line_gross')::numeric,
                    importe_neto_nativo = (v_calc->>'line_net')::numeric,
                    importe_bruto_cup_equivalente = round((v_calc->>'line_gross')::numeric * v_linea.tasa_cambio_cup,2),
                    importe_neto_cup_equivalente = (v_calc->>'cup_net')::numeric
                WHERE id = v_id;
            END IF;
            IF v_cantidad > v_anterior THEN
                v_ruta := public.fn_resolver_origen_venta(v_linea.id_producto, v_tpv);
                IF v_ruta->>'status' IS DISTINCT FROM 'success' THEN
                    RAISE EXCEPTION '%', COALESCE(v_ruta->>'message','Ruta de inventario no disponible') USING ERRCODE = '23514';
                END IF;
                IF v_ruta->>'descontar' = 'sku' AND v_linea.id_ubicacion IS NOT NULL THEN
                    IF NOT EXISTS (
                        SELECT 1 FROM public.app_dat_layout_almacen la
                        JOIN public.app_dat_almacen a ON a.id = la.id_almacen
                        WHERE la.id = v_linea.id_ubicacion AND la.deleted_at IS NULL
                          AND a.id_tienda = v_tienda AND la.id_almacen = (v_ruta->>'id_almacen')::bigint
                    ) THEN
                        RAISE EXCEPTION 'La ubicacion no corresponde al almacen de venta del TPV' USING ERRCODE = '42501';
                    END IF;
                    IF v_presentacion IS NULL THEN
                        SELECT pp.id INTO STRICT v_presentacion FROM public.app_dat_producto_presentacion pp
                        WHERE pp.id_producto = v_linea.id_producto AND pp.es_base IS TRUE;
                    END IF;
                    v_stock := public.fn_ejecutar_entrega_fisica_v3(
                        v_linea.id_producto, v_linea.id_ubicacion, v_presentacion,
                        v_cantidad - v_anterior, 4, v_id, v_linea.id_variante,
                        v_linea.id_opcion_variante, v_operacion, v_actor, 'edicion producto-v1'
                    );
                ELSE
                    IF v_ruta->>'descontar' = 'sku' AND (v_linea.id_variante IS NOT NULL OR v_linea.id_opcion_variante IS NOT NULL) THEN
                        RAISE EXCEPTION 'La variante requiere una ubicacion de inventario verificable' USING ERRCODE = '23514';
                    END IF;
                    v_base := CASE WHEN v_presentacion IS NULL THEN v_cantidad - v_anterior
                                   ELSE public.fn_cantidad_en_base(v_presentacion, v_cantidad - v_anterior) END;
                    v_stock := public.fn_descontar_venta_enrutada_v2(v_linea.id_producto, v_base, v_tpv, v_id, 4, false);
                END IF;
                IF v_stock->>'status' IS DISTINCT FROM 'success' THEN
                    RAISE EXCEPTION '%', COALESCE(v_stock->>'message','No se pudo ajustar el inventario') USING ERRCODE = '23514';
                END IF;
            ELSIF v_cantidad < v_anterior THEN
                PERFORM public.fn_m01_restituir_stock_edicion_v1(v_id, v_anterior, v_cantidad);
            END IF;
        END LOOP;
        IF NOT EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos
                       WHERE id_operacion = v_operacion AND cantidad > 0) THEN
            RAISE EXCEPTION 'Para quitar todos los productos utiliza la cancelacion de la orden' USING ERRCODE = '23514';
        END IF;
        UPDATE public.app_dat_operacion_venta v SET es_pagada = NOT EXISTS (
            SELECT 1 FROM public.app_dat_extraccion_productos e
            WHERE e.id_operacion = v_operacion AND e.cantidad > 0
              AND (e.seleccion_pendiente OR e.importe_neto_nativo > (
                  SELECT COALESCE(sum(a.monto_nativo),0) FROM public.app_dat_pago_aplicacion a WHERE a.id_extraccion = e.id
              ))
        ) WHERE v.id_operacion = v_operacion;
        PERFORM pg_catalog.set_config('app.m01_venta_v1_interna', COALESCE(v_pago_interno,''), true);
        INSERT INTO public.app_dat_log_modificacion_orden (id_operacion, uuid_usuario, accion, detalle)
        VALUES (v_operacion, v_actor, 'edicion_producto_v1', p_solicitud);
        INSERT INTO public.app_dat_operacion_offline_idempotencia
            (client_uuid,id_operacion,tipo,uuid_usuario,m01_solicitud,m01_id_tienda)
        VALUES (v_uuid,v_operacion,'edicion_v1',v_actor,p_solicitud,v_tienda);
    END IF;

    SELECT COALESCE(jsonb_agg(jsonb_build_object('moneda',s.moneda_venta,'monto',s.monto::text)), '[]'::jsonb)
      INTO v_saldo FROM (
        SELECT e.moneda_venta, sum(e.importe_neto_nativo - COALESCE(a.pagado,0)) AS monto
        FROM public.app_dat_extraccion_productos e
        LEFT JOIN LATERAL (SELECT sum(pa.monto_nativo) AS pagado FROM public.app_dat_pago_aplicacion pa
                           WHERE pa.id_extraccion = e.id) a ON true
        WHERE e.id_operacion = v_operacion AND e.cantidad > 0
        GROUP BY e.moneda_venta HAVING sum(e.importe_neto_nativo - COALESCE(a.pagado,0)) > 0
        ORDER BY e.moneda_venta
    ) s;
    RETURN jsonb_build_object('status','success','id_operacion',v_operacion,
        'idempotent',v_idempotente,'monedas_habilitadas',v_monedas,'pendiente_cobro',v_saldo);
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_m01_editar_orden_pendiente_v1(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_editar_orden_pendiente_v1(jsonb) TO authenticated;

COMMIT;
