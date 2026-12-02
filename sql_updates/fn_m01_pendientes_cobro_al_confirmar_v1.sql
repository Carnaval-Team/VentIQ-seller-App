BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.fn_m01_registrar_venta_v1(jsonb)')) IS DISTINCT FROM '99bd5a559c3b79cb438c34f6121d14b1'
       OR (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.fn_m01_registrar_pagos_v1(jsonb)')) IS DISTINCT FROM '7fe8c70875271742a102f560fe16ae36'
       OR (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.fn_m01_editar_orden_pendiente_v1(jsonb)')) IS DISTINCT FROM 'c9d53eb847674f9f26c30bf5dbcae7bc'
       OR (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.fn_registrar_cambio_estado_operacion(bigint,smallint,uuid)')) IS DISTINCT FROM '20356b701d3d2002dfc65dc11d93c7ae' THEN
        RAISE EXCEPTION 'Los contratos de newa cambiaron: comparar antes de instalar. No eliminar este preflight';
    END IF;
    IF to_regprocedure('public.fn_m01_registrar_orden_pendiente_v1(jsonb)') IS NOT NULL
       OR to_regprocedure('public.fn_m01_confirmar_orden_pendiente_v1(jsonb)') IS NOT NULL THEN
        RAISE EXCEPTION 'El contrato diferido ya existe: comparar antes de reemplazar';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.fn_m01_registrar_orden_pendiente_v1(p_solicitud jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog
SET lock_timeout = '3s'
AS $function$
DECLARE
    v_resultado jsonb;
    v_operacion bigint;
    v_interna text;
BEGIN
    IF auth.uid() IS NULL OR p_solicitud->>'version_monetaria' IS DISTINCT FROM 'producto-v1'
       OR p_solicitud->'cobro_diferido' IS DISTINCT FROM 'true'::jsonb THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_resultado := public.fn_m01_registrar_venta_v1(p_solicitud);
    IF v_resultado->>'status' IS DISTINCT FROM 'success' THEN
        RAISE EXCEPTION 'No se pudo registrar la orden pendiente' USING ERRCODE = '23514';
    END IF;
    v_operacion := (v_resultado->>'id_operacion')::bigint;
    IF v_operacion IS NULL THEN
        RAISE EXCEPTION 'Falta identidad de la orden' USING ERRCODE = '23514';
    END IF;
    PERFORM 1 FROM public.app_dat_operaciones WHERE id=v_operacion FOR UPDATE;
    IF v_resultado->>'idempotent' IS DISTINCT FROM 'true' THEN
        IF EXISTS (SELECT 1 FROM public.app_dat_pago_venta WHERE id_operacion_venta=v_operacion) THEN
            RAISE EXCEPTION 'El alta pendiente no puede registrar cobros' USING ERRCODE = '23514';
        END IF;
        v_interna := current_setting('app.m01_venta_v1_interna',true);
        PERFORM set_config('app.m01_venta_v1_interna','yes',true);
        UPDATE public.app_dat_operacion_venta SET es_pagada=false WHERE id_operacion=v_operacion;
        PERFORM set_config('app.m01_venta_v1_interna',COALESCE(v_interna,''),true);
    END IF;
    RETURN v_resultado;
END;
$function$;
REVOKE ALL ON FUNCTION public.fn_m01_registrar_orden_pendiente_v1(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_registrar_orden_pendiente_v1(jsonb) TO authenticated;

CREATE FUNCTION public.fn_m01_confirmar_orden_pendiente_v1(p_solicitud jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog
SET lock_timeout = '3s'
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_operacion bigint := (p_solicitud->>'id_operacion')::bigint;
    v_accion text := p_solicitud->>'accion';
    v_uuid uuid;
    v_tienda bigint;
    v_tpv bigint;
    v_version text;
    v_mesa bigint;
    v_venta_uuid uuid;
    v_cxc boolean;
    v_pagos jsonb;
    v_resultado jsonb;
    v_existente public.app_dat_operacion_offline_idempotencia%ROWTYPE;
BEGIN
    IF v_actor IS NULL OR v_operacion IS NULL
       OR p_solicitud->>'version_monetaria' IS DISTINCT FROM 'producto-v1'
       OR v_accion IS NULL OR v_accion NOT IN ('contexto','cobrar') THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF v_accion='cobrar' THEN
        v_uuid := (p_solicitud->>'client_uuid')::uuid;
        IF v_uuid IS NULL THEN RAISE EXCEPTION 'Falta identidad del cobro' USING ERRCODE = '22023'; END IF;
        PERFORM pg_advisory_xact_lock(hashtextextended(v_uuid::text,0));
    END IF;
    SELECT o.id_tienda,v.id_tpv,v.version_monetaria,v.id_mesa
      INTO v_tienda,v_tpv,v_version,v_mesa
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta v ON v.id_operacion=o.id
    WHERE o.id=v_operacion FOR UPDATE OF o,v;
    IF NOT FOUND THEN RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501'; END IF;
    IF public.fn_config_tienda_puede_escribir(v_tienda) IS DISTINCT FROM true AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_vendedor s
        JOIN public.app_dat_trabajadores w ON w.id=s.id_trabajador
        JOIN public.app_dat_tpv t ON t.id=s.id_tpv
        WHERE s.uuid=v_actor AND w.uuid=v_actor AND w.deleted_at IS NULL
          AND s.id_tpv=v_tpv AND w.id_tienda=v_tienda AND t.id_tienda=v_tienda
    ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF v_version IS DISTINCT FROM 'producto-v1' OR v_mesa IS NOT NULL THEN
        RAISE EXCEPTION 'Utiliza el contrato de la orden o cuenta de mesa' USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.app_dat_operacion_offline_idempotencia i
                   WHERE i.id_operacion=v_operacion AND i.tipo='venta_v1'
                     AND i.m01_solicitud->'cobro_diferido'='true'::jsonb) THEN
        RAISE EXCEPTION 'Orden v1 anterior sin evidencia de cobro diferido. Revisar sus pagos; no se reinterpretan automaticamente' USING ERRCODE = '23514';
    END IF;
    IF v_accion='cobrar' THEN
        SELECT * INTO v_existente FROM public.app_dat_operacion_offline_idempotencia
        WHERE client_uuid=v_uuid FOR UPDATE;
        IF FOUND THEN
            IF v_existente.tipo IS DISTINCT FROM 'cierre_v1'
               OR v_existente.uuid_usuario IS DISTINCT FROM v_actor
               OR v_existente.id_operacion IS DISTINCT FROM v_operacion
               OR v_existente.m01_solicitud IS DISTINCT FROM p_solicitud THEN
                RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada' USING ERRCODE = '42501';
            END IF;
            RETURN jsonb_build_object('status','success','idempotent',true,'id_operacion',v_operacion);
        END IF;
    END IF;
    IF (SELECT estado FROM public.app_dat_estado_operacion WHERE id_operacion=v_operacion
        ORDER BY created_at DESC,id DESC LIMIT 1) IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'La orden ya no esta pendiente. Recarga el detalle' USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.app_dat_ajuste_linea_v1 a
               JOIN public.app_dat_extraccion_productos e ON e.id=a.id_extraccion
               WHERE e.id_operacion=v_operacion) THEN
        RAISE EXCEPTION 'La orden tiene ajustes y requiere revision' USING ERRCODE = '23514';
    END IF;
    SELECT i.client_uuid INTO STRICT v_venta_uuid FROM public.app_dat_operacion_offline_idempotencia i
    WHERE i.id_operacion=v_operacion AND i.tipo='venta_v1';
    IF NOT EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos WHERE id_operacion=v_operacion AND cantidad>0) THEN
        RAISE EXCEPTION 'La orden esta vacia; utiliza cancelacion' USING ERRCODE = '23514';
    END IF;
    SELECT EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos e
                   WHERE e.id_operacion=v_operacion AND e.cantidad>0 AND e.seleccion_pendiente
                     AND e.importe_neto_nativo>0) INTO v_cxc;
    IF EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos e
               WHERE e.id_operacion=v_operacion AND e.cantidad>0
                 AND (e.version_monetaria IS DISTINCT FROM 'producto-v1'
                      OR e.id_linea_cliente IS NULL OR e.moneda_venta IS NULL
                      OR e.moneda_venta NOT IN ('CUP','USD') OR e.seleccion_pendiente IS NULL
                      OR e.importe_neto_nativo IS NULL OR e.importe_neto_nativo<0
                      OR e.importe_neto_nativo::text IN ('NaN','Infinity','-Infinity')
                      OR e.cantidad::text IN ('NaN','Infinity','-Infinity')
                      OR (NOT e.seleccion_pendiente
                          AND e.importe_neto_nativo>(SELECT COALESCE(sum(a.monto_nativo),0)
                              FROM public.app_dat_pago_aplicacion a WHERE a.id_extraccion=e.id)
                          AND NOT EXISTS (SELECT 1 FROM public.app_nom_medio_pago m
                              WHERE m.id=e.id_medio_pago_seleccionado AND m.es_activo IS TRUE))
                      OR e.importe_neto_nativo < (SELECT COALESCE(sum(a.monto_nativo),0)
                          FROM public.app_dat_pago_aplicacion a WHERE a.id_extraccion=e.id))) THEN
        RAISE EXCEPTION 'Detalle monetario inconsistente: requiere revision' USING ERRCODE = '23514';
    END IF;
    WITH saldos AS (
        SELECT e.id_linea_cliente,e.moneda_venta,e.id_medio_pago_seleccionado AS medio,
               e.importe_neto_nativo-COALESCE(a.pagado,0) AS saldo
        FROM public.app_dat_extraccion_productos e
        LEFT JOIN LATERAL (SELECT sum(p.monto_nativo) AS pagado FROM public.app_dat_pago_aplicacion p
                           WHERE p.id_extraccion=e.id) a ON true
        WHERE e.id_operacion=v_operacion AND e.cantidad>0 AND NOT e.seleccion_pendiente
    ), grupos AS (
        SELECT s.moneda_venta,s.medio,m.denominacion,m.es_efectivo,sum(s.saldo) AS monto,
               jsonb_agg(jsonb_build_object('id_linea_cliente',s.id_linea_cliente,
                   'monto_nativo',s.saldo::text) ORDER BY s.id_linea_cliente) AS aplicaciones
        FROM saldos s JOIN public.app_nom_medio_pago m ON m.id=s.medio
        WHERE s.saldo>0 GROUP BY s.moneda_venta,s.medio,m.denominacion,m.es_efectivo
    ) SELECT COALESCE(jsonb_agg(jsonb_build_object('moneda',g.moneda_venta,
          'id_medio_pago',g.medio,'medio_nombre',g.denominacion,'es_efectivo',g.es_efectivo,
          'monto_nativo',g.monto::text,'aplicaciones',g.aplicaciones)
          ORDER BY g.moneda_venta,g.medio),'[]'::jsonb) INTO v_pagos FROM grupos g;
    IF v_accion='contexto' THEN
        RETURN jsonb_build_object('status','success','id_operacion',v_operacion,
            'client_uuid_venta',v_venta_uuid,'cuenta_por_cobrar',v_cxc,'pagos',v_pagos);
    END IF;
    IF v_cxc THEN RAISE EXCEPTION 'Las cuentas por cobrar se gestionan desde administracion' USING ERRCODE = '23514'; END IF;
    IF p_solicitud->>'client_uuid_venta' IS DISTINCT FROM v_venta_uuid::text
       OR p_solicitud->'pagos' IS DISTINCT FROM v_pagos THEN
        RAISE EXCEPTION 'El total pendiente cambio. Revisa antes de confirmar' USING ERRCODE = '40001';
    END IF;
    v_resultado := public.fn_m01_registrar_pagos_v1(p_solicitud || jsonb_build_object('client_uuid',gen_random_uuid()));
    IF v_resultado->>'status' IS DISTINCT FROM 'success' OR v_resultado->>'es_pagada' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'No se pudo cubrir el total pendiente' USING ERRCODE = '23514';
    END IF;
    PERFORM public.fn_registrar_cambio_estado_operacion(v_operacion,2::smallint,v_actor);
    IF (SELECT estado FROM public.app_dat_estado_operacion WHERE id_operacion=v_operacion
        ORDER BY created_at DESC,id DESC LIMIT 1) IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'El cierre no se confirmo; el cobro se revierte' USING ERRCODE = '23514';
    END IF;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid,id_operacion,tipo,uuid_usuario,m01_solicitud,m01_id_tienda)
    VALUES (v_uuid,v_operacion,'cierre_v1',v_actor,p_solicitud,v_tienda);
    RETURN v_resultado || jsonb_build_object('client_uuid',v_uuid,'estado',2);
END;
$function$;
REVOKE ALL ON FUNCTION public.fn_m01_confirmar_orden_pendiente_v1(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_confirmar_orden_pendiente_v1(jsonb) TO authenticated;

DO $guardas$
DECLARE
    v_def text;
    v_ancla text;
    v_guarda text;
BEGIN
    v_def := pg_get_functiondef('public.fn_m01_editar_orden_pendiente_v1(jsonb)'::regprocedure);
    v_ancla := '    IF v_mesa IS NOT NULL THEN';
    IF position(v_ancla IN v_def)=0 THEN RAISE EXCEPTION 'No se encontro la guarda de edicion revisada'; END IF;
    v_guarda := $guard$
    IF NOT EXISTS (SELECT 1 FROM public.app_dat_operacion_offline_idempotencia i
                   WHERE i.id_operacion=v_operacion AND i.tipo='venta_v1'
                     AND i.m01_solicitud->'cobro_diferido'='true'::jsonb) THEN
        RAISE EXCEPTION 'Orden v1 anterior sin evidencia de cobro diferido: requiere revision' USING ERRCODE = '23514';
    END IF;
$guard$;
    EXECUTE replace(v_def,v_ancla,v_guarda || v_ancla);
    v_def := pg_get_functiondef('public.fn_registrar_cambio_estado_operacion(bigint,smallint,uuid)'::regprocedure);
    v_ancla := '    IF p_nuevo_estado NOT IN (1, 2, 3, 4) THEN';
    IF position(v_ancla IN v_def)=0 THEN RAISE EXCEPTION 'No se encontro la guarda de cierre revisada'; END IF;
    v_guarda := $guard$
    IF EXISTS (
        SELECT 1 FROM public.app_dat_operacion_offline_idempotencia i
        WHERE i.id_operacion=p_id_operacion AND i.tipo='venta_v1'
          AND i.m01_solicitud->'cobro_diferido'='true'::jsonb
    ) THEN
        PERFORM 1 FROM public.app_dat_operaciones WHERE id=p_id_operacion FOR UPDATE;
        IF p_nuevo_estado=2 AND EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos e
                   WHERE e.id_operacion=p_id_operacion AND e.cantidad>0 AND NOT e.seleccion_pendiente
                     AND e.importe_neto_nativo>(SELECT COALESCE(sum(a.monto_nativo),0)
                         FROM public.app_dat_pago_aplicacion a WHERE a.id_extraccion=e.id)) THEN
            RAISE EXCEPTION 'Registra el cobro real antes de completar la orden' USING ERRCODE = '23514';
        END IF;
    END IF;
$guard$;
    EXECUTE replace(v_def,v_ancla,v_guarda || v_ancla);
    IF to_regprocedure('public.fn_m01_cobrar_saldo_pendiente_v1(jsonb)') IS NOT NULL THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.fn_m01_cobrar_saldo_pendiente_v1(jsonb) FROM PUBLIC,anon,authenticated';
    END IF;
END;
$guardas$;
NOTIFY pgrst,'reload schema';
COMMIT;
