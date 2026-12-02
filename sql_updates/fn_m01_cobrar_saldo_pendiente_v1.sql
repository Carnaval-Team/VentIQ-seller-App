BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
    IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.fn_m01_registrar_pagos_v1(jsonb)'))
       IS DISTINCT FROM '7fe8c70875271742a102f560fe16ae36'
       OR (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.fn_registrar_cambio_estado_operacion(bigint,smallint,uuid)'))
       IS DISTINCT FROM '20356b701d3d2002dfc65dc11d93c7ae' THEN
        RAISE EXCEPTION 'Revisar los cuerpos de cobro y cierre antes de instalar este contrato en newa';
    END IF;
    IF to_regprocedure('public.fn_m01_cobrar_saldo_pendiente_v1(jsonb)') IS NOT NULL THEN
        RAISE EXCEPTION 'El contrato de cobro del saldo ya existe: comparar antes de reemplazar';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.fn_m01_cobrar_saldo_pendiente_v1(p_solicitud jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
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
    IF v_accion = 'cobrar' THEN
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
        RAISE EXCEPTION 'Este cobro solo admite pendientes producto-v1 fuera de cuentas de mesa' USING ERRCODE = '23514';
    END IF;
    IF v_accion='cobrar' THEN
        SELECT * INTO v_existente FROM public.app_dat_operacion_offline_idempotencia
        WHERE client_uuid=v_uuid FOR UPDATE;
        IF FOUND THEN
            IF v_existente.tipo IS DISTINCT FROM 'pago_v1'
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
        RAISE EXCEPTION 'La orden ya no esta pendiente. Recarga su detalle' USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.app_dat_ajuste_linea_v1 a
               JOIN public.app_dat_extraccion_productos e ON e.id=a.id_extraccion
               WHERE e.id_operacion=v_operacion) THEN
        RAISE EXCEPTION 'La orden tiene ajustes y requiere revision administrativa' USING ERRCODE = '23514';
    END IF;
    SELECT i.client_uuid INTO STRICT v_venta_uuid FROM public.app_dat_operacion_offline_idempotencia i
    WHERE i.id_operacion=v_operacion AND i.tipo='venta_v1';
    SELECT EXISTS(SELECT 1 FROM public.app_dat_extraccion_productos e
                  WHERE e.id_operacion=v_operacion AND e.cantidad>0 AND e.seleccion_pendiente
                    AND e.importe_neto_nativo>0) INTO v_cxc;
    IF NOT EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos
                   WHERE id_operacion=v_operacion AND cantidad>0) THEN
        RAISE EXCEPTION 'La orden esta vacia; utiliza cancelacion' USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos e
               WHERE e.id_operacion=v_operacion AND e.cantidad>0
                 AND (e.version_monetaria IS DISTINCT FROM 'producto-v1'
                      OR e.id_linea_cliente IS NULL OR e.moneda_venta IS NULL
                      OR e.moneda_venta NOT IN ('CUP','USD') OR e.seleccion_pendiente IS NULL
                      OR e.importe_neto_nativo IS NULL OR e.importe_neto_nativo<0
                      OR e.importe_neto_nativo::text IN ('NaN','Infinity','-Infinity')
                      OR e.cantidad::text IN ('NaN','Infinity','-Infinity')
                      OR (NOT e.seleccion_pendiente AND e.id_medio_pago_seleccionado IS NULL)
                      OR e.importe_neto_nativo < (SELECT COALESCE(sum(a.monto_nativo),0)
                          FROM public.app_dat_pago_aplicacion a WHERE a.id_extraccion=e.id))) THEN
        RAISE EXCEPTION 'Saldo inconsistente: requiere revision administrativa' USING ERRCODE = '23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.app_dat_extraccion_productos e
               JOIN public.app_nom_medio_pago m ON m.id=e.id_medio_pago_seleccionado
               WHERE e.id_operacion=v_operacion AND NOT e.seleccion_pendiente
                 AND m.es_activo IS DISTINCT FROM true
                 AND e.importe_neto_nativo > (SELECT COALESCE(sum(a.monto_nativo),0)
                     FROM public.app_dat_pago_aplicacion a WHERE a.id_extraccion=e.id)) THEN
        RAISE EXCEPTION 'El saldo tiene un medio inactivo; requiere revision administrativa' USING ERRCODE = '23514';
    END IF;
    WITH saldos AS (
        SELECT e.id_linea_cliente,e.moneda_venta,e.id_medio_pago_seleccionado AS medio,
               e.importe_neto_nativo-COALESCE(a.pagado,0) AS saldo
        FROM public.app_dat_extraccion_productos e
        LEFT JOIN LATERAL (SELECT sum(p.monto_nativo) AS pagado FROM public.app_dat_pago_aplicacion p
                           WHERE p.id_extraccion=e.id) a ON true
        WHERE e.id_operacion=v_operacion AND e.cantidad>0 AND NOT e.seleccion_pendiente
    ), grupos AS (
        SELECT s.moneda_venta,s.medio,m.denominacion,m.es_efectivo,
               sum(s.saldo) AS monto,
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
        RAISE EXCEPTION 'El saldo cambio. Revisa los importes antes de confirmar' USING ERRCODE = '40001';
    END IF;
    v_resultado := public.fn_m01_registrar_pagos_v1(p_solicitud);
    IF v_resultado->>'status' IS DISTINCT FROM 'success'
       OR v_resultado->>'es_pagada' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'No se pudo cubrir la obligacion completa' USING ERRCODE = '23514';
    END IF;
    PERFORM public.fn_registrar_cambio_estado_operacion(v_operacion,2::smallint,v_actor);
    RETURN v_resultado || jsonb_build_object('estado',2);
END;
$function$;
REVOKE ALL ON FUNCTION public.fn_m01_cobrar_saldo_pendiente_v1(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_cobrar_saldo_pendiente_v1(jsonb) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
