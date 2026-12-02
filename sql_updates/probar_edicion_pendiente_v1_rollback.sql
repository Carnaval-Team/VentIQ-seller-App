BEGIN;

SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $test$
DECLARE
    v_seed record;
    v_producto record;
    v_actor uuid;
    v_operacion bigint;
    v_medio smallint;
    v_linea1 uuid := gen_random_uuid();
    v_linea2 uuid := gen_random_uuid();
    v_linea3 uuid := gen_random_uuid();
    v_venta_uuid uuid := gen_random_uuid();
    v_e1 bigint;
    v_e3 bigint;
    v_sel jsonb;
    v_payload jsonb;
    v_request jsonb;
    v_context jsonb;
    v_base jsonb;
    v_result jsonb;
    v_quote jsonb;
    v_cobro jsonb;
    v_pagos_antes jsonb;
    v_before integer;
    v_stock_antes integer;
    v_error text;
BEGIN
    IF to_regprocedure('public.fn_m01_editar_orden_pendiente_v1(jsonb)') IS NULL
       OR to_regprocedure('public.fn_m01_registrar_pagos_v1(jsonb)') IS NULL
       OR to_regprocedure('public.fn_m01_confirmar_orden_pendiente_v1(jsonb)') IS NULL THEN
        RAISE EXCEPTION 'Instala primero fn_m01_pendientes_cobro_al_confirmar_v1.sql en newa';
    END IF;
    IF has_function_privilege('anon', 'public.fn_m01_editar_orden_pendiente_v1(jsonb)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'public.fn_m01_restituir_stock_edicion_v1(bigint,numeric,numeric)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.fn_m01_editar_orden_pendiente_v1(jsonb)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.fn_m01_confirmar_orden_pendiente_v1(jsonb)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.fn_m01_confirmar_orden_pendiente_v1(jsonb)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Privilegios incorrectos en las funciones nuevas';
    END IF;

    SELECT o.id_tienda, v.id_tpv, v.id_revision_politica, v.id_constancia_politica,
           r.uuid_actor AS actor
    INTO v_seed
    FROM public.app_dat_operacion_venta v
    JOIN public.app_dat_operaciones o ON o.id = v.id_operacion
    JOIN public.app_dat_politica_moneda_revision r ON r.id = v.id_revision_politica
    WHERE v.version_monetaria = 'producto-v1' AND v.id_mesa IS NULL
      AND r.monedas_habilitadas ? 'CUP' AND r.monedas_habilitadas ? 'USD'
      AND r.forzar_moneda_venta IS NOT TRUE
    ORDER BY o.id DESC LIMIT 1;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Falta una venta v1 de mostrador con politica CUP/USD para obtener el contexto del fixture';
    END IF;
    v_actor := v_seed.actor;
    PERFORM set_config('request.jwt.claim.sub', v_actor::text, true);
    PERFORM set_config('request.jwt.claims', jsonb_build_object('sub',v_actor,'role','authenticated')::text, true);
    IF public.fn_config_tienda_puede_escribir(v_seed.id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'El actor de la revision ya no administra la tienda del fixture; seleccionar otro contexto autorizado';
    END IF;
    SELECT p.id AS id_producto, s.id_ubicacion, s.id_presentacion
      INTO v_producto
    FROM public.app_dat_producto p
    CROSS JOIN LATERAL public.fn_inventario_saldo_por_clave(NULL::bigint,p.id) s
    JOIN public.app_dat_producto_presentacion pp ON pp.id = s.id_presentacion AND pp.id_producto = p.id AND pp.es_base IS TRUE
    JOIN public.app_dat_layout_almacen la ON la.id = s.id_ubicacion AND la.deleted_at IS NULL
    WHERE p.id_tienda = v_seed.id_tienda AND p.deleted_at IS NULL
      AND p.es_servicio IS DISTINCT FROM true AND p.es_elaborado IS DISTINCT FROM true
      AND p.es_por_lotes IS DISTINCT FROM true
      AND COALESCE(s.id_variante,0) = 0 AND COALESCE(s.id_opcion_variante,0) = 0
      AND s.cantidad_final >= 10
      AND (public.fn_resolver_origen_venta(p.id,v_seed.id_tpv)->>'descontar') = 'sku'
      AND la.id_almacen = (public.fn_resolver_origen_venta(p.id,v_seed.id_tpv)->>'id_almacen')::bigint
    ORDER BY p.id, s.id_ubicacion LIMIT 1;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Falta un producto fisico simple, sin lotes, con 10 unidades base en el almacen de venta del TPV del fixture';
    END IF;
    SELECT m.id INTO v_medio FROM public.app_nom_medio_pago m
    WHERE m.es_activo AND m.id NOT IN (998,999)
    ORDER BY m.es_efectivo DESC, m.id LIMIT 1;
    IF v_medio IS NULL THEN RAISE EXCEPTION 'Falta un medio real activo'; END IF;

    PERFORM set_config('app.m01_venta_v1_interna','yes',true);
    INSERT INTO public.app_dat_operaciones (id_tipo_operacion,uuid,id_tienda)
    VALUES (2,v_actor,v_seed.id_tienda) RETURNING id INTO v_operacion;
    INSERT INTO public.app_dat_operacion_venta
        (id_operacion,id_tpv,es_pagada,version_monetaria,id_revision_politica,id_constancia_politica)
    VALUES (v_operacion,v_seed.id_tpv,false,'producto-v1',v_seed.id_revision_politica,v_seed.id_constancia_politica);
    INSERT INTO public.app_dat_estado_operacion (id_operacion,estado,uuid)
    SELECT v_operacion,1,v_actor WHERE NOT EXISTS (
        SELECT 1 FROM public.app_dat_estado_operacion WHERE id_operacion = v_operacion
    );
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid,id_operacion,tipo,uuid_usuario,m01_solicitud,m01_id_tienda)
    VALUES (v_venta_uuid,v_operacion,'venta_v1',v_actor,'{"fixture_edicion":true,"cobro_diferido":true}',v_seed.id_tienda);
    PERFORM set_config('app.m01_venta_v1_interna','',true);

    v_context := jsonb_build_object('accion','contexto','version_monetaria','producto-v1','id_operacion',v_operacion::text);
    v_result := public.fn_m01_editar_orden_pendiente_v1(v_context);
    IF v_result->>'status' IS DISTINCT FROM 'success' THEN RAISE EXCEPTION 'Fallo leyendo contexto'; END IF;
    v_sel := jsonb_build_object(
        'id_linea_cliente',v_linea1,'id_producto',v_producto.id_producto::text,'cantidad','1',
        'moneda_venta','USD','seleccion_cobro',jsonb_build_object('tipo','medio_pago','id_medio_pago',v_medio),
        'precio_unitario_nativo','10.00','descuento_manual_unitario_nativo','0.00',
        'snapshot_precio',jsonb_build_object('valor_publicado','10.00'),
        'snapshot_tasa',jsonb_build_object('valor_publicado','1010.00','evidencia_publicacion','fixture-edicion'),
        'snapshot_ajustes_automaticos','[]'::jsonb
    );
    v_payload := jsonb_build_object('seleccion',v_sel,'id_ubicacion',v_producto.id_ubicacion,'id_presentacion',v_producto.id_presentacion);
    v_request := v_context || jsonb_build_object('accion','editar','client_uuid',gen_random_uuid(),
        'base','[]'::jsonb,'operaciones',jsonb_build_array(jsonb_build_object('op','add','payload',v_payload)));
    PERFORM public.fn_m01_editar_orden_pendiente_v1(v_request);
    SELECT id INTO STRICT v_e1 FROM public.app_dat_extraccion_productos
    WHERE id_operacion = v_operacion AND id_linea_cliente = v_linea1;
    v_request := v_context || jsonb_build_object('accion','editar','client_uuid',gen_random_uuid(),
        'base',jsonb_build_array(jsonb_build_object('id_extraccion',v_e1::text,'cantidad','1')),
        'operaciones',jsonb_build_array(jsonb_build_object('op','update','id_extraccion',v_e1,'nueva_cantidad',2)));
    PERFORM public.fn_m01_editar_orden_pendiente_v1(v_request);
    IF NOT EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos WHERE id = v_e1
                   AND cantidad = 2 AND tasa_cambio_cup = 1010 AND importe_neto_nativo = 20
                   AND importe_neto_cup_equivalente = 20200) THEN
        RAISE EXCEPTION 'No se conservaron precio, moneda o tasa historica';
    END IF;

    PERFORM public.fn_m01_registrar_pagos_v1(jsonb_build_object(
        'version_monetaria','producto-v1','client_uuid',gen_random_uuid(),'client_uuid_venta',v_venta_uuid,
        'pagos',jsonb_build_array(jsonb_build_object('moneda','USD','id_medio_pago',v_medio,'monto_nativo','10.00',
            'aplicaciones',jsonb_build_array(jsonb_build_object('id_linea_cliente',v_linea1,'monto_nativo','10.00'))))
    ));
    SELECT COALESCE(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb) INTO v_pagos_antes
    FROM public.app_dat_pago_venta p WHERE p.id IN (
        SELECT a.id_pago FROM public.app_dat_pago_aplicacion a
        JOIN public.app_dat_extraccion_productos e ON e.id = a.id_extraccion WHERE e.id_operacion = v_operacion
    );
    IF (SELECT sum((p->>'monto_cup_equivalente')::numeric)
        FROM jsonb_array_elements(v_pagos_antes) p) IS DISTINCT FROM 10100 THEN
        RAISE EXCEPTION 'El cobro inicial no conservo su equivalente historico';
    END IF;

    v_sel := v_sel || jsonb_build_object('id_linea_cliente',v_linea2,'precio_unitario_nativo','12.00',
        'snapshot_precio',jsonb_build_object('valor_publicado','12.00'),
        'snapshot_tasa',jsonb_build_object('valor_publicado','1100.00','evidencia_publicacion','fixture-edicion-nueva'));
    v_payload := v_payload || jsonb_build_object('seleccion',v_sel);
    v_request := v_context || jsonb_build_object('accion','editar','client_uuid',gen_random_uuid(),
        'base',jsonb_build_array(jsonb_build_object('id_extraccion',v_e1::text,'cantidad','2')),
        'operaciones',jsonb_build_array(jsonb_build_object('op','add','payload',v_payload)));
    PERFORM public.fn_m01_editar_orden_pendiente_v1(v_request);
    SELECT count(*) INTO v_before FROM public.app_dat_inventario_productos i
    JOIN public.app_dat_extraccion_productos e ON e.id = i.id_extraccion WHERE e.id_operacion = v_operacion;
    v_result := public.fn_m01_editar_orden_pendiente_v1(v_request);
    IF v_result->>'idempotent' IS DISTINCT FROM 'true' OR v_before <> (
        SELECT count(*) FROM public.app_dat_inventario_productos i
        JOIN public.app_dat_extraccion_productos e ON e.id = i.id_extraccion WHERE e.id_operacion = v_operacion
    ) THEN RAISE EXCEPTION 'El replay duplico la linea o el inventario'; END IF;

    SELECT jsonb_agg(jsonb_build_object('id_extraccion',e.id::text,'cantidad',e.cantidad::text) ORDER BY e.id)
    INTO v_base FROM public.app_dat_extraccion_productos e WHERE e.id_operacion = v_operacion AND e.cantidad > 0;
    v_sel := v_sel || jsonb_build_object('id_linea_cliente',v_linea3,'moneda_venta','CUP','precio_unitario_nativo','100.00',
        'snapshot_precio',jsonb_build_object('valor_publicado','100.00'),
        'snapshot_tasa',jsonb_build_object('valor_publicado','1.00','evidencia_publicacion','fixture-cup'));
    v_request := v_context || jsonb_build_object('accion','editar','client_uuid',gen_random_uuid(),'base',v_base,
        'operaciones',jsonb_build_array(jsonb_build_object('op','add','payload',v_payload || jsonb_build_object('seleccion',v_sel))));
    PERFORM public.fn_m01_editar_orden_pendiente_v1(v_request);
    SELECT id INTO STRICT v_e3 FROM public.app_dat_extraccion_productos
    WHERE id_operacion = v_operacion AND id_linea_cliente = v_linea3;
    IF (SELECT COALESCE(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb)
        FROM public.app_dat_pago_venta p WHERE p.id IN (
            SELECT a.id_pago FROM public.app_dat_pago_aplicacion a
            JOIN public.app_dat_extraccion_productos e ON e.id = a.id_extraccion WHERE e.id_operacion = v_operacion
        )) IS DISTINCT FROM v_pagos_antes THEN
        RAISE EXCEPTION 'Agregar productos reescribio el cobro que ya existia';
    END IF;
    PERFORM public.fn_m01_registrar_pagos_v1(jsonb_build_object(
        'version_monetaria','producto-v1','client_uuid',gen_random_uuid(),'client_uuid_venta',v_venta_uuid,
        'pagos',jsonb_build_array(jsonb_build_object('moneda','USD','id_medio_pago',v_medio,'monto_nativo','22.00',
            'aplicaciones',jsonb_build_array(
                jsonb_build_object('id_linea_cliente',v_linea1,'monto_nativo','10.00'),
                jsonb_build_object('id_linea_cliente',v_linea2,'monto_nativo','12.00')
            )))
    ));
    IF (SELECT sum(importe_cup_equivalente) FROM public.app_dat_pago_aplicacion
        WHERE id_extraccion IN (SELECT id FROM public.app_dat_extraccion_productos WHERE id_operacion = v_operacion)) IS DISTINCT FROM 33400 THEN
        RAISE EXCEPTION 'El cobro no uso las tasas individuales de las lineas';
    END IF;
    SELECT COALESCE(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb) INTO v_pagos_antes
    FROM public.app_dat_pago_venta p WHERE p.id IN (
        SELECT a.id_pago FROM public.app_dat_pago_aplicacion a
        JOIN public.app_dat_extraccion_productos e ON e.id = a.id_extraccion WHERE e.id_operacion = v_operacion
    );
    IF (SELECT sum((p->>'monto_cup_equivalente')::numeric)
        FROM jsonb_array_elements(v_pagos_antes) p) IS DISTINCT FROM 33400 THEN
        RAISE EXCEPTION 'La tabla de pagos no coincide con las aplicaciones historicas';
    END IF;
    SELECT jsonb_agg(jsonb_build_object('id_extraccion',e.id::text,'cantidad',e.cantidad::text) ORDER BY e.id)
    INTO v_base FROM public.app_dat_extraccion_productos e WHERE e.id_operacion = v_operacion AND e.cantidad > 0;
    BEGIN
        PERFORM public.fn_m01_editar_orden_pendiente_v1(v_context || jsonb_build_object(
            'accion','editar','client_uuid',gen_random_uuid(),'base',v_base,
            'operaciones',jsonb_build_array(jsonb_build_object('op','update','id_extraccion',v_e1,'nueva_cantidad',1))));
        RAISE EXCEPTION 'Se permitio reducir una obligacion ya cobrada';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
        IF v_error NOT LIKE 'La linea tiene cobros aplicados%' THEN RAISE; END IF;
    END;
    SELECT count(*) INTO v_before FROM public.app_dat_extraccion_productos WHERE id_operacion = v_operacion;
    SELECT count(*) INTO v_stock_antes FROM public.app_dat_inventario_productos i
    JOIN public.app_dat_extraccion_productos e ON e.id = i.id_extraccion WHERE e.id_operacion = v_operacion;
    BEGIN
        PERFORM public.fn_m01_editar_orden_pendiente_v1(v_context || jsonb_build_object(
            'accion','editar','client_uuid',gen_random_uuid(),'base',v_base,
            'operaciones',jsonb_build_array(
                jsonb_build_object('op','add','payload',v_payload || jsonb_build_object(
                    'seleccion',v_sel || jsonb_build_object('id_linea_cliente',gen_random_uuid()))),
                jsonb_build_object('op','update','id_extraccion',v_e1,'nueva_cantidad',3))));
        RAISE EXCEPTION 'Se permitio aumentar una linea con cobros aplicados';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT;
        IF v_error NOT LIKE 'La linea tiene cobros aplicados%' THEN RAISE; END IF;
    END;
    IF v_before <> (SELECT count(*) FROM public.app_dat_extraccion_productos WHERE id_operacion = v_operacion)
       OR v_stock_antes <> (SELECT count(*) FROM public.app_dat_inventario_productos i
           JOIN public.app_dat_extraccion_productos e ON e.id = i.id_extraccion WHERE e.id_operacion = v_operacion) THEN
        RAISE EXCEPTION 'El fallo parcial no revirtio lineas e inventario';
    END IF;
    v_request := v_context || jsonb_build_object('accion','editar','client_uuid',gen_random_uuid(),'base',v_base,
        'operaciones',jsonb_build_array(jsonb_build_object('op','remove','id_extraccion',v_e3)));
    PERFORM public.fn_m01_editar_orden_pendiente_v1(v_request);
    IF (SELECT COALESCE(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb)
        FROM public.app_dat_pago_venta p WHERE p.id IN (
            SELECT a.id_pago FROM public.app_dat_pago_aplicacion a
            JOIN public.app_dat_extraccion_productos e ON e.id = a.id_extraccion WHERE e.id_operacion = v_operacion
        )) IS DISTINCT FROM v_pagos_antes THEN
        RAISE EXCEPTION 'Editar una linea sin cobrar reescribio pagos existentes';
    END IF;
    IF (SELECT cantidad FROM public.app_dat_extraccion_productos WHERE id = v_e3) IS DISTINCT FROM 0
       OR (SELECT cantidad FROM public.app_dat_extraccion_productos WHERE id = v_e1) IS DISTINCT FROM 2
       OR (SELECT sum(monto_nativo) FROM public.app_dat_pago_aplicacion
           WHERE id_extraccion IN (SELECT id FROM public.app_dat_extraccion_productos WHERE id_operacion = v_operacion)) <> 32
       OR (SELECT es_pagada FROM public.app_dat_operacion_venta WHERE id_operacion = v_operacion) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'La eliminacion de una linea sin cobrar altero cobros o saldos';
    END IF;
    BEGIN
        PERFORM public.fn_m01_editar_orden_pendiente_v1(v_request || jsonb_build_object('base','[]'::jsonb));
        RAISE EXCEPTION 'La misma clave acepto otro payload';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    SELECT jsonb_agg(jsonb_build_object('id_extraccion',e.id::text,'cantidad',e.cantidad::text) ORDER BY e.id)
    INTO v_base FROM public.app_dat_extraccion_productos e WHERE e.id_operacion=v_operacion AND e.cantidad>0;
    v_sel := v_sel || jsonb_build_object('id_linea_cliente',gen_random_uuid());
    PERFORM public.fn_m01_editar_orden_pendiente_v1(v_context || jsonb_build_object(
        'accion','editar','client_uuid',gen_random_uuid(),'base',v_base,
        'operaciones',jsonb_build_array(jsonb_build_object('op','add',
            'payload',v_payload || jsonb_build_object('seleccion',v_sel)))));
    v_quote := public.fn_m01_confirmar_orden_pendiente_v1(jsonb_build_object(
        'version_monetaria','producto-v1','accion','contexto','id_operacion',v_operacion));
    IF v_quote->>'cuenta_por_cobrar' IS DISTINCT FROM 'false'
       OR jsonb_array_length(v_quote->'pagos') <> 1
       OR v_quote #>> '{pagos,0,moneda}' IS DISTINCT FROM 'CUP'
       OR (v_quote #>> '{pagos,0,monto_nativo}')::numeric IS DISTINCT FROM 100 THEN
        RAISE EXCEPTION 'El saldo nuevo se clasifico como cuenta por cobrar o incluyo dinero ya recibido';
    END IF;
    v_cobro := jsonb_build_object('version_monetaria','producto-v1','accion','cobrar',
        'id_operacion',v_operacion,'client_uuid',gen_random_uuid(),
        'client_uuid_venta',v_quote->'client_uuid_venta','pagos',v_quote->'pagos');
    SELECT COALESCE(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb) INTO v_pagos_antes
    FROM public.app_dat_pago_venta p WHERE p.id_operacion_venta=v_operacion;
    SELECT count(*) INTO v_stock_antes FROM public.app_dat_inventario_productos i
    JOIN public.app_dat_extraccion_productos e ON e.id=i.id_extraccion WHERE e.id_operacion=v_operacion;
    BEGIN
        PERFORM public.fn_m01_confirmar_orden_pendiente_v1(v_cobro || jsonb_build_object('pagos','[]'::jsonb));
        RAISE EXCEPTION 'Se completo una orden sin registrar su saldo';
    EXCEPTION WHEN serialization_failure THEN NULL;
    END;
    PERFORM public.fn_m01_confirmar_orden_pendiente_v1(v_cobro);
    v_result := public.fn_m01_confirmar_orden_pendiente_v1(v_cobro);
    IF v_result->>'idempotent' IS DISTINCT FROM 'true'
       OR (SELECT estado FROM public.app_dat_estado_operacion WHERE id_operacion=v_operacion
           ORDER BY created_at DESC,id DESC LIMIT 1) IS DISTINCT FROM 2
       OR (SELECT count(*) FROM public.app_dat_pago_venta WHERE id_operacion_venta=v_operacion)
          <> jsonb_array_length(v_pagos_antes)+1
       OR (SELECT sum(p.monto) FROM public.app_dat_pago_venta p
           WHERE p.id_operacion_venta=v_operacion AND p.moneda='CUP') IS DISTINCT FROM 100
       OR v_stock_antes <> (SELECT count(*) FROM public.app_dat_inventario_productos i
           JOIN public.app_dat_extraccion_productos e ON e.id=i.id_extraccion WHERE e.id_operacion=v_operacion)
       OR v_pagos_antes IS DISTINCT FROM (SELECT COALESCE(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb)
           FROM public.app_dat_pago_venta p WHERE p.id IN (
               SELECT (j->>'id')::bigint FROM jsonb_array_elements(v_pagos_antes) j)) THEN
        RAISE EXCEPTION 'Cobrar el saldo altero pagos anteriores, duplico cobro/stock o no completo la orden';
    END IF;
    PERFORM set_config('request.jwt.claim.sub',gen_random_uuid()::text,true);
    PERFORM set_config('request.jwt.claims','{}',true);
    BEGIN
        PERFORM public.fn_m01_editar_orden_pendiente_v1(v_context);
        RAISE EXCEPTION 'Otro actor accedio a la orden';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    PERFORM set_config('request.jwt.claim.sub','',true);
    BEGIN
        PERFORM public.fn_m01_editar_orden_pendiente_v1(v_context);
        RAISE EXCEPTION 'Se acepto una llamada sin actor';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
    PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',v_actor,'role','authenticated')::text,true);
    v_venta_uuid := gen_random_uuid();
    PERFORM set_config('app.m01_venta_v1_interna','yes',true);
    INSERT INTO public.app_dat_operaciones (id_tipo_operacion,uuid,id_tienda)
    VALUES (2,v_actor,v_seed.id_tienda) RETURNING id INTO v_operacion;
    INSERT INTO public.app_dat_operacion_venta
        (id_operacion,id_tpv,es_pagada,version_monetaria,id_revision_politica,id_constancia_politica)
    VALUES (v_operacion,v_seed.id_tpv,false,'producto-v1',v_seed.id_revision_politica,v_seed.id_constancia_politica);
    INSERT INTO public.app_dat_estado_operacion (id_operacion,estado,uuid)
    SELECT v_operacion,1,v_actor WHERE NOT EXISTS (
        SELECT 1 FROM public.app_dat_estado_operacion WHERE id_operacion=v_operacion);
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid,id_operacion,tipo,uuid_usuario,m01_solicitud,m01_id_tienda)
    VALUES (v_venta_uuid,v_operacion,'venta_v1',v_actor,'{"fixture_edicion":true,"cobro_diferido":true}',v_seed.id_tienda);
    PERFORM set_config('app.m01_venta_v1_interna','',true);
    v_context := jsonb_build_object('accion','contexto','version_monetaria','producto-v1','id_operacion',v_operacion);
    v_sel := v_sel || jsonb_build_object('id_linea_cliente',gen_random_uuid(),'moneda_venta','CUP',
        'cantidad','1','precio_unitario_nativo','1000.00','snapshot_precio',jsonb_build_object('valor_publicado','1000.00'));
    PERFORM public.fn_m01_editar_orden_pendiente_v1(v_context || jsonb_build_object(
        'accion','editar','client_uuid',gen_random_uuid(),'base','[]'::jsonb,
        'operaciones',jsonb_build_array(jsonb_build_object('op','add',
            'payload',v_payload || jsonb_build_object('seleccion',v_sel)))));
    SELECT jsonb_agg(jsonb_build_object('id_extraccion',e.id::text,'cantidad',e.cantidad::text) ORDER BY e.id)
      INTO v_base FROM public.app_dat_extraccion_productos e WHERE e.id_operacion=v_operacion AND e.cantidad>0;
    v_sel := v_sel || jsonb_build_object('id_linea_cliente',gen_random_uuid(),
        'precio_unitario_nativo','200.00','snapshot_precio',jsonb_build_object('valor_publicado','200.00'));
    PERFORM public.fn_m01_editar_orden_pendiente_v1(v_context || jsonb_build_object(
        'accion','editar','client_uuid',gen_random_uuid(),'base',v_base,
        'operaciones',jsonb_build_array(jsonb_build_object('op','add',
            'payload',v_payload || jsonb_build_object('seleccion',v_sel)))));
    v_quote := public.fn_m01_confirmar_orden_pendiente_v1(v_context);
    IF EXISTS (SELECT 1 FROM public.app_dat_pago_venta WHERE id_operacion_venta=v_operacion)
       OR (SELECT sum((p->>'monto_nativo')::numeric) FROM jsonb_array_elements(v_quote->'pagos') p) IS DISTINCT FROM 1200 THEN
        RAISE EXCEPTION '1000 + 200 sin abonos reales debe cotizar 1200 sin registrar cobros anticipados';
    END IF;
    BEGIN
        PERFORM public.fn_registrar_cambio_estado_operacion(v_operacion,2::smallint,v_actor);
        RAISE EXCEPTION 'La ruta de estado permitio completar sin cobrar';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    v_cobro := jsonb_build_object('version_monetaria','producto-v1','accion','cobrar',
        'id_operacion',v_operacion,'client_uuid',gen_random_uuid(),
        'client_uuid_venta',v_quote->'client_uuid_venta','pagos',v_quote->'pagos');
    PERFORM public.fn_m01_confirmar_orden_pendiente_v1(v_cobro);
    v_result := public.fn_m01_confirmar_orden_pendiente_v1(v_cobro);
    IF v_result->>'idempotent' IS DISTINCT FROM 'true'
       OR (SELECT sum(monto) FROM public.app_dat_pago_venta WHERE id_operacion_venta=v_operacion) IS DISTINCT FROM 1200
       OR (SELECT count(*) FROM public.app_dat_pago_venta WHERE id_operacion_venta=v_operacion) <> 1
       OR (SELECT estado FROM public.app_dat_estado_operacion WHERE id_operacion=v_operacion
           ORDER BY created_at DESC,id DESC LIMIT 1) IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'Confirmar debe cobrar 1200 una sola vez y completar la orden';
    END IF;
    RAISE NOTICE 'OK: total 1000+200=1200, sin cobros anticipados, abonos reales, snapshots, stock, permisos, cierre y replay. Todo se revierte.';
END;
$test$;

ROLLBACK;
