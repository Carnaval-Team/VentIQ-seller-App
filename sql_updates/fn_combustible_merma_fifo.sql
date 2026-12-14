-- Merma de un combustible atribuida al isotanque que el FIFO está consumiendo.
--
-- Las ventas no eligen tanque: fn_combustible_asignacion_fifo las vierte, por
-- fecha de operación, sobre los saldos ordenados por la primera recepción.
-- Una extracción con motivo «Merma» hace lo mismo con la cantidad extraída:
-- se anota en el producto y se reparte desde el tanque que todavía tiene
-- saldo después de esas ventas. Si no alcanza, la extracción se revierte.
--
-- Una merma cancelada o devuelta (estado 3/4) deja de contar, igual que una
-- recepción. El «Mermar» de un tanque concreto sigue escribiendo ese tanque:
-- avisa con ventiq.merma_tanque_explicito para que esta función no lo duplique.
--
-- Volver a ejecutarlo no duplica el parche.

CREATE OR REPLACE FUNCTION public.fn_combustible_atribuir_merma_fifo(p_id_operacion bigint)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_uid        uuid := auth.uid();
    v_tienda     bigint;
    v_creador    uuid;
    v_motivo     text;
    v_nota       text;
    v_prod       record;
    v_fila       record;
    v_pendiente  numeric;
    v_total      numeric;
    v_tomar      numeric;
    v_atribucion jsonb := '[]'::jsonb;
BEGIN
    IF coalesce(current_setting('ventiq.merma_tanque_explicito', true), '') = '1' THEN
        RETURN jsonb_build_object('status', 'omitido', 'motivo', 'tanque_explicito');
    END IF;

    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Se requiere un usuario autenticado'
            USING ERRCODE = '42501';
    END IF;

    SELECT o.id_tienda, o.uuid, NULLIF(btrim(COALESCE(o.observaciones, '')), '')
      INTO v_tienda, v_creador, v_nota
      FROM public.app_dat_operaciones o
     WHERE o.id = p_id_operacion;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'ID_OPERACION_INVALIDA: la operación % no existe', p_id_operacion
            USING ERRCODE = '22023';
    END IF;

    IF v_uid IS DISTINCT FROM v_creador
       AND NOT (
            COALESCE(public.fn_user_is_gerente_or_superadmin(v_tienda), false)
            OR EXISTS (
                SELECT 1 FROM public.app_dat_dueno d
                 WHERE d.uuid = v_uid AND d.id_tienda = v_tienda
            )
       ) THEN
        RAISE EXCEPTION 'Solo quien registró la extracción, el dueño, un gerente o un superadmin puede atribuir la merma de combustible'
            USING ERRCODE = '42501';
    END IF;

    SELECT lower(btrim(m.denominacion))
      INTO v_motivo
      FROM public.app_dat_operacion_extraccion oe
      JOIN public.app_nom_motivo_extraccion m ON m.id = oe.id_motivo_operacion
     WHERE oe.id_operacion = p_id_operacion;

    IF v_motivo IS NULL OR v_motivo NOT IN ('merma', 'merma / daño') THEN
        RETURN jsonb_build_object('status', 'omitido', 'motivo', 'no_es_merma');
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.fdi_dat_combustible_movimiento m
         WHERE m.id_operacion = p_id_operacion
           AND m.tipo = 'merma'
    ) THEN
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                   'id_producto', x.id_producto,
                   'isotanque',   x.isotanque,
                   'cantidad',    x.cantidad
               ) ORDER BY x.id), '[]'::jsonb)
          INTO v_atribucion
          FROM public.fdi_dat_combustible_movimiento x
         WHERE x.id_operacion = p_id_operacion
           AND x.tipo = 'merma';

        RETURN jsonb_build_object(
            'status',            'ok',
            'idempotent_replay', true,
            'id_operacion',      p_id_operacion,
            'atribucion',        v_atribucion,
            'mensaje',           'Merma ya atribuida a los isotanques'
        );
    END IF;

    FOR v_prod IN
        SELECT ep.id_producto,
               sum(public.fn_cantidad_en_base(ep.id_presentacion, ep.cantidad)) AS cantidad
          FROM public.app_dat_extraccion_productos ep
          JOIN public.app_dat_producto p
            ON p.id = ep.id_producto
           AND p.id_tienda = v_tienda
           AND COALESCE(p.es_combustible, false)
           AND p.deleted_at IS NULL
         WHERE ep.id_operacion = p_id_operacion
         GROUP BY ep.id_producto
    LOOP
        IF COALESCE(v_prod.cantidad, 0) <= 0 THEN
            CONTINUE;
        END IF;

        WITH mov AS (
            SELECT m.id AS mov_id,
                   m.isotanque,
                   m.tipo,
                   m.created_at,
                   CASE WHEN m.tipo = 'inicial' THEN m.cantidad
                        WHEN m.tipo = 'merma'
                             THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4) THEN 0 ELSE -m.cantidad END
                        WHEN m.tipo = 'recepcion'
                             THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4) THEN 0 ELSE m.cantidad END
                        ELSE 0 END AS delta
              FROM public.fdi_dat_combustible_movimiento m
              LEFT JOIN LATERAL (
                    SELECT eo.estado AS ultimo_estado
                      FROM public.app_dat_estado_operacion eo
                     WHERE eo.id_operacion = m.id_operacion
                     ORDER BY eo.id DESC
                     LIMIT 1
              ) e ON true
             WHERE m.id_tienda = v_tienda
               AND m.id_producto = v_prod.id_producto
               AND m.isotanque <> 'SIN ASIGNAR'
        ),
        saldo AS (
            SELECT mv.isotanque,
                   GREATEST(COALESCE(sum(mv.delta), 0), 0) AS saldo,
                   min(mv.created_at) FILTER (WHERE mv.tipo = 'recepcion') AS primera_recepcion,
                   min(mv.mov_id) AS primer_id
              FROM mov mv
             GROUP BY mv.isotanque
        ),
        asignado AS (
            SELECT f.isotanque, sum(f.cantidad) AS vendido
              FROM public.fn_combustible_asignacion_fifo(v_tienda, v_prod.id_producto, NULL, NULL) f
             WHERE f.isotanque <> 'SIN ASIGNAR'
             GROUP BY f.isotanque
        )
        SELECT COALESCE(sum(GREATEST(s.saldo - COALESCE(a.vendido, 0), 0)), 0)
          INTO v_total
          FROM saldo s
          LEFT JOIN asignado a ON a.isotanque = s.isotanque;

        IF v_prod.cantidad > v_total THEN
            RAISE EXCEPTION 'MERMA_EXCEDE_EXISTENCIA: la merma de % excede la existencia teórica disponible de % en los isotanques',
                v_prod.cantidad, GREATEST(v_total, 0)
                USING ERRCODE = 'P0001';
        END IF;

        v_pendiente := v_prod.cantidad;
        FOR v_fila IN
            WITH mov AS (
                SELECT m.id AS mov_id,
                       m.isotanque,
                       m.tipo,
                       m.created_at,
                       CASE WHEN m.tipo = 'inicial' THEN m.cantidad
                            WHEN m.tipo = 'merma'
                                 THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4) THEN 0 ELSE -m.cantidad END
                            WHEN m.tipo = 'recepcion'
                                 THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4) THEN 0 ELSE m.cantidad END
                            ELSE 0 END AS delta
                  FROM public.fdi_dat_combustible_movimiento m
                  LEFT JOIN LATERAL (
                        SELECT eo.estado AS ultimo_estado
                          FROM public.app_dat_estado_operacion eo
                         WHERE eo.id_operacion = m.id_operacion
                         ORDER BY eo.id DESC
                         LIMIT 1
                  ) e ON true
                 WHERE m.id_tienda = v_tienda
                   AND m.id_producto = v_prod.id_producto
                   AND m.isotanque <> 'SIN ASIGNAR'
            ),
            saldo AS (
                SELECT mv.isotanque,
                       GREATEST(COALESCE(sum(mv.delta), 0), 0) AS saldo,
                       min(mv.created_at) FILTER (WHERE mv.tipo = 'recepcion') AS primera_recepcion,
                       min(mv.mov_id) AS primer_id
                  FROM mov mv
                 GROUP BY mv.isotanque
            ),
            asignado AS (
                SELECT f.isotanque, sum(f.cantidad) AS vendido
                  FROM public.fn_combustible_asignacion_fifo(v_tienda, v_prod.id_producto, NULL, NULL) f
                 WHERE f.isotanque <> 'SIN ASIGNAR'
                 GROUP BY f.isotanque
            )
            SELECT s.isotanque,
                   GREATEST(s.saldo - COALESCE(a.vendido, 0), 0) AS queda
              FROM saldo s
              LEFT JOIN asignado a ON a.isotanque = s.isotanque
             WHERE GREATEST(s.saldo - COALESCE(a.vendido, 0), 0) > 0
             ORDER BY COALESCE(s.primera_recepcion, 'infinity'::timestamptz), s.primer_id
        LOOP
            EXIT WHEN v_pendiente <= 0;
            v_tomar := LEAST(v_fila.queda, v_pendiente);
            INSERT INTO public.fdi_dat_combustible_movimiento (
                id_tienda, id_producto, isotanque, tipo, cantidad,
                id_operacion, nota, created_by
            ) VALUES (
                v_tienda, v_prod.id_producto, v_fila.isotanque, 'merma', v_tomar,
                p_id_operacion, v_nota, v_uid
            );
            v_atribucion := v_atribucion || jsonb_build_object(
                'id_producto', v_prod.id_producto,
                'isotanque',   v_fila.isotanque,
                'cantidad',    v_tomar
            );
            v_pendiente := v_pendiente - v_tomar;
        END LOOP;

        IF v_pendiente > 0.0001 THEN
            RAISE EXCEPTION 'MERMA_EXCEDE_EXISTENCIA: la merma de % excede la existencia teórica disponible de % en los isotanques',
                v_prod.cantidad, GREATEST(v_total, 0)
                USING ERRCODE = 'P0001';
        END IF;
    END LOOP;

    RETURN jsonb_build_object(
        'status',            'ok',
        'idempotent_replay', false,
        'id_operacion',      p_id_operacion,
        'atribucion',        v_atribucion,
        'mensaje',           'Merma atribuida por orden de llegada'
    );
END;
$function$;

COMMENT ON FUNCTION public.fn_combustible_atribuir_merma_fifo(bigint)
    IS 'Reparte una extracción con motivo Merma entre los isotanques con saldo, en el mismo orden FIFO que las ventas (primera recepción, id). Si no alcanza, revierte. Omite el reparto cuando el llamador fijó el tanque.';

REVOKE ALL ON FUNCTION public.fn_combustible_atribuir_merma_fifo(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_combustible_atribuir_merma_fifo(bigint) TO authenticated, service_role;

DO $patch$
DECLARE
    v_def text;
    v_nuevo text;
BEGIN
    -- El saldo FIFO y el resumen dejan de contar una merma cancelada o devuelta.
    v_def := replace(pg_get_functiondef('public.fn_combustible_asignacion_fifo(bigint,bigint,date,date)'::regprocedure), E'\r', '');
    v_nuevo := replace(
        v_def,
        'WHEN m.tipo = ''merma''     THEN -m.cantidad',
        E'WHEN m.tipo = ''merma''\n                         THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4) THEN 0 ELSE -m.cantidad END'
    );
    IF v_nuevo = v_def AND position('m.tipo = ''merma''' in v_def) > 0
       AND position('WHEN m.tipo = ''merma''' in v_def) > 0
       AND position('THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4) THEN 0 ELSE -m.cantidad END' in v_def) = 0 THEN
        RAISE EXCEPTION 'No se pudo parchear el saldo FIFO de la merma';
    END IF;
    IF v_nuevo IS DISTINCT FROM v_def THEN
        EXECUTE v_nuevo;
    END IF;

    v_def := replace(pg_get_functiondef('public.fn_combustible_resumen(bigint,date,date)'::regprocedure), E'\r', '');
    v_nuevo := replace(
        v_def,
        E'CASE WHEN m.tipo = ''recepcion''\n                    THEN NOT (COALESCE(e.ultimo_estado, 0) IN (3, 4))',
        E'CASE WHEN m.tipo = ''recepcion'' OR m.tipo = ''merma''\n                    THEN NOT (COALESCE(e.ultimo_estado, 0) IN (3, 4))'
    );
    IF v_nuevo = v_def AND position('OR m.tipo = ''merma''' in v_def) = 0 THEN
        RAISE EXCEPTION 'No se pudo parchear el resumen para la merma cancelada';
    END IF;
    IF v_nuevo IS DISTINCT FROM v_def THEN
        EXECUTE v_nuevo;
    END IF;

    v_def := replace(pg_get_functiondef('public.fn_combustible_detalle(bigint,bigint,text,date,date)'::regprocedure), E'\r', '');
    v_nuevo := replace(
        v_def,
        E'CASE WHEN m.tipo = ''recepcion''\n                            THEN COALESCE(e.ultimo_estado, 0) IN (3, 4)',
        E'CASE WHEN m.tipo = ''recepcion'' OR m.tipo = ''merma''\n                            THEN COALESCE(e.ultimo_estado, 0) IN (3, 4)'
    );
    IF v_nuevo = v_def AND position('m.tipo = ''recepcion'' OR m.tipo = ''merma''' in v_def) = 0 THEN
        RAISE EXCEPTION 'No se pudo parchear el detalle para la merma cancelada';
    END IF;
    IF v_nuevo IS DISTINCT FROM v_def THEN
        EXECUTE v_nuevo;
    END IF;

    v_def := replace(pg_get_functiondef('public.fn_crear_extraccion_con_movimiento_v2(text,bigint,bigint,text,jsonb,uuid)'::regprocedure), E'\r', '');
    IF position('fn_combustible_atribuir_merma_fifo' in v_def) = 0 THEN
        v_nuevo := replace(
            v_def,
            E'    UPDATE public.app_dat_extraccion_v2_solicitud\n       SET estado = ''completado'', id_operacion = v_id_operacion,\n           respuesta = v_respuesta, completed_at = now()\n     WHERE id = v_solicitud.id;',
            E'    v_respuesta := v_respuesta || jsonb_build_object(\n        ''combustible_merma'', public.fn_combustible_atribuir_merma_fifo(v_id_operacion));\n\n    UPDATE public.app_dat_extraccion_v2_solicitud\n       SET estado = ''completado'', id_operacion = v_id_operacion,\n           respuesta = v_respuesta, completed_at = now()\n     WHERE id = v_solicitud.id;'
        );
        IF v_nuevo = v_def THEN
            RAISE EXCEPTION 'No se pudo enganchar la merma FIFO a la extracción v2';
        END IF;
        EXECUTE v_nuevo;
    END IF;

    -- La merma sin isotanque usa el reparto. La de un tanque concreto avisa
    -- para no escribir la fila dos veces.
    v_def := replace(pg_get_functiondef('public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)'::regprocedure), E'\r', '');
    IF position('ventiq.merma_tanque_explicito' in v_def) = 0 THEN
        IF position('v_atribucion' in v_def) = 0 THEN
            v_def := replace(
                v_def,
                'v_nota           text := NULLIF(btrim(COALESCE(p_nota, '''')), '''');',
                E'v_nota           text := NULLIF(btrim(COALESCE(p_nota, '''')), '''');\n    v_atribucion     jsonb;'
            );
        END IF;

        v_def := replace(
            v_def,
            E'    IF v_iso IS NULL THEN\n        RAISE EXCEPTION ''ISOTANQUE_REQUERIDO: indique el isotanque a mermar''\n            USING ERRCODE = ''22023'';\n    END IF;\n\n',
            ''
        );

        v_def := replace(
            v_def,
            E'    IF FOUND THEN\n        IF v_existente.tipo <> ''merma''\n           OR v_existente.id_tienda <> p_id_tienda\n           OR v_existente.id_producto <> p_id_producto\n           OR v_existente.cantidad <> p_cantidad\n           OR (v_iso IS NOT NULL AND v_existente.isotanque <> v_iso) THEN',
            E'    IF FOUND THEN\n        IF v_iso IS NULL THEN\n            SELECT COALESCE(sum(x.cantidad), 0)\n              INTO v_existencia\n              FROM public.fdi_dat_combustible_movimiento x\n             WHERE x.id_operacion = v_existente.id_operacion\n               AND x.tipo = ''merma''\n               AND x.id_producto = p_id_producto;\n\n            IF v_existente.tipo <> ''merma''\n               OR v_existente.id_tienda <> p_id_tienda\n               OR v_existente.id_producto <> p_id_producto\n               OR v_existencia <> p_cantidad THEN\n                RAISE EXCEPTION ''IDEMPOTENCY_KEY_REUSED: la clave % ya se usó con otra merma de combustible'', p_idempotency_key\n                    USING ERRCODE = ''22023'';\n            END IF;\n\n            SELECT COALESCE(jsonb_agg(jsonb_build_object(\n                       ''isotanque'', x.isotanque,\n                       ''cantidad'',  x.cantidad\n                   ) ORDER BY x.id), ''[]''::jsonb)\n              INTO v_atribucion\n              FROM public.fdi_dat_combustible_movimiento x\n             WHERE x.id_operacion = v_existente.id_operacion\n               AND x.tipo = ''merma''\n               AND x.id_producto = p_id_producto;\n\n            RETURN jsonb_build_object(\n                ''status'',            ''ok'',\n                ''idempotent_replay'', true,\n                ''id_movimiento'',     v_existente.id,\n                ''id_operacion'',      v_existente.id_operacion,\n                ''id_tienda'',         v_existente.id_tienda,\n                ''id_producto'',       v_existente.id_producto,\n                ''cantidad'',          p_cantidad,\n                ''atribucion'',        v_atribucion,\n                ''tipo'',              ''merma'',\n                ''mensaje'',           ''Merma ya registrada con esa clave: no se duplicó nada''\n            );\n        END IF;\n\n        IF v_existente.tipo <> ''merma''\n           OR v_existente.id_tienda <> p_id_tienda\n           OR v_existente.id_producto <> p_id_producto\n           OR v_existente.cantidad <> p_cantidad\n           OR (v_iso IS NOT NULL AND v_existente.isotanque <> v_iso) THEN'
        );

        v_def := replace(
            v_def,
            'WHEN ''merma''   THEN -m.cantidad',
            E'WHEN ''merma''   THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4)\n                                              THEN 0 ELSE -m.cantidad END'
        );

        v_def := replace(
            v_def,
            '    -- Existencia teórica con las MISMAS reglas que fn_combustible_resumen:',
            E'    IF v_iso IS NOT NULL THEN\n    -- Existencia teórica con las MISMAS reglas que fn_combustible_resumen:'
        );

        v_def := replace(
            v_def,
            E'            p_cantidad, GREATEST(v_existencia, 0), v_iso\n            USING ERRCODE = ''P0001'';\n    END IF;\n\n    -- Stock real por ubicación',
            E'            p_cantidad, GREATEST(v_existencia, 0), v_iso\n            USING ERRCODE = ''P0001'';\n    END IF;\n    END IF;\n\n    -- Stock real por ubicación'
        );

        v_def := replace(
            v_def,
            '    v_extraccion := public.fn_crear_extraccion_con_movimiento_v2(',
            E'    IF v_iso IS NOT NULL THEN\n        PERFORM set_config(''ventiq.merma_tanque_explicito'', ''1'', true);\n    END IF;\n\n    v_extraccion := public.fn_crear_extraccion_con_movimiento_v2('
        );

        v_def := replace(
            v_def,
            E'        p_observaciones       := COALESCE(v_nota,\n                                          ''Merma de combustible por isotanque '' || v_iso),',
            E'        p_observaciones       := COALESCE(v_nota,\n                                          CASE WHEN v_iso IS NULL\n                                               THEN ''Merma de combustible atribuida por orden de llegada''\n                                               ELSE ''Merma de combustible por isotanque '' || v_iso END),'
        );

        v_def := replace(
            v_def,
            E'    INSERT INTO public.fdi_dat_combustible_movimiento (\n        id_tienda, id_producto, isotanque, tipo, cantidad,\n        id_operacion, id_compra_linea, nota, created_by, idempotency_key\n    ) VALUES (\n        p_id_tienda, p_id_producto, v_iso, ''merma'', p_cantidad,\n        v_id_operacion, NULL, v_nota, v_uid, p_idempotency_key\n    )\n    RETURNING id INTO v_id_movimiento;',
            E'    IF v_iso IS NULL THEN\n        UPDATE public.fdi_dat_combustible_movimiento m\n           SET idempotency_key = p_idempotency_key\n         WHERE m.id = (\n                SELECT x.id\n                  FROM public.fdi_dat_combustible_movimiento x\n                 WHERE x.id_operacion = v_id_operacion\n                   AND x.tipo = ''merma''\n                   AND x.id_producto = p_id_producto\n                 ORDER BY x.id\n                 LIMIT 1\n               )\n           AND m.idempotency_key IS NULL;\n\n        SELECT COALESCE(jsonb_agg(jsonb_build_object(\n                   ''isotanque'', x.isotanque,\n                   ''cantidad'',  x.cantidad\n               ) ORDER BY x.id), ''[]''::jsonb),\n               min(x.id)\n          INTO v_atribucion, v_id_movimiento\n          FROM public.fdi_dat_combustible_movimiento x\n         WHERE x.id_operacion = v_id_operacion\n           AND x.tipo = ''merma''\n           AND x.id_producto = p_id_producto;\n\n        IF v_atribucion = ''[]''::jsonb THEN\n            RAISE EXCEPTION ''EXTRACCION_FALLIDA: la merma no quedó atribuida a ningún isotanque''\n                USING ERRCODE = ''P0001'';\n        END IF;\n\n        RETURN jsonb_build_object(\n            ''status'',            ''ok'',\n            ''idempotent_replay'', false,\n            ''id_movimiento'',     v_id_movimiento,\n            ''id_operacion'',      v_id_operacion,\n            ''id_tienda'',         p_id_tienda,\n            ''id_producto'',       p_id_producto,\n            ''cantidad'',          p_cantidad,\n            ''atribucion'',        v_atribucion,\n            ''tipo'',              ''merma'',\n            ''motivo'',            v_motivo_nombre,\n            ''mensaje'',           ''Merma registrada en el producto y atribuida por orden de llegada''\n        );\n    END IF;\n\n    INSERT INTO public.fdi_dat_combustible_movimiento (\n        id_tienda, id_producto, isotanque, tipo, cantidad,\n        id_operacion, id_compra_linea, nota, created_by, idempotency_key\n    ) VALUES (\n        p_id_tienda, p_id_producto, v_iso, ''merma'', p_cantidad,\n        v_id_operacion, NULL, v_nota, v_uid, p_idempotency_key\n    )\n    RETURNING id INTO v_id_movimiento;'
        );

        IF position('ventiq.merma_tanque_explicito' in v_def) = 0
           OR position('fn_combustible no' in v_def) > 0 THEN
            RAISE EXCEPTION 'No se pudo parchear fn_combustible_registrar_merma para el reparto FIFO';
        END IF;
        IF position('v_atribucion' in v_def) = 0 THEN
            RAISE EXCEPTION 'fn_combustible_registrar_merma quedó sin v_atribucion';
        END IF;
        EXECUTE v_def;
    END IF;
END;
$patch$;
