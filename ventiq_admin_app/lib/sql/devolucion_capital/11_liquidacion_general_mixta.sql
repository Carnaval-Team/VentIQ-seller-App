-- Liquidación general mixta: incluye productos combustibles y no combustibles
-- en `fn_fdi_capital_general` para que una sola liquidación atribuya y devuelva
-- el capital FIFO de todos los productos vendidos en el período.
--
-- Nota: `fn_fdi_crear_liquidacion_combustible` sigue existiendo aparte para
-- cierres por isotanque; `fdi_dat_liquidacion_orden.id_operacion_venta` (UNIQUE)
-- impide liquidar dos veces la misma orden por ambas vías.

CREATE OR REPLACE FUNCTION public.fn_fdi_capital_general(
    p_id_tienda bigint,
    p_desde date,
    p_hasta date,
    p_modo text,
    p_excluir_liquidacion bigint DEFAULT NULL::bigint
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_modo    text := lower(coalesce(nullif(trim(p_modo), ''), 'creacion'));
    v_out     jsonb := '[]'::jsonb;
    v_consumo jsonb := '[]'::jsonb;
    v_ln      record;
    v_aportes bigint[];
    v_pagos   bigint[];
    v_inv     bigint[];
    v_nombres text[];
    v_vias    text[];
    v_monedas text[];
    v_pend    numeric[];
    v_bases   numeric[];
    v_obj     numeric;
    v_monto   numeric;
    i         integer;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    FOR v_ln IN
        WITH vendido AS (
            SELECT ep.id_producto, sum(ep.cantidad) AS cantidad
              FROM public._fdi_ops_elegibles(p_id_tienda, p_desde, p_hasta, v_modo) e
              JOIN public.app_dat_extraccion_productos ep ON ep.id_operacion = e.id
              JOIN public.app_dat_producto pr
                ON pr.id = ep.id_producto AND pr.id_tienda = p_id_tienda
             WHERE ep.cantidad > 0
             GROUP BY ep.id_producto
        ),
        previo AS (
            SELECT l.id_producto, COALESCE(sum(v.cantidad), 0) AS cantidad
              FROM public.fdi_dat_venta_linea v
              JOIN public.fdi_dat_compra_linea l ON l.id = v.id_compra_linea
             WHERE v.id_tienda = p_id_tienda
               AND (p_excluir_liquidacion IS NULL OR v.id_liquidacion <> p_excluir_liquidacion)
             GROUP BY l.id_producto
        ),
        lineas AS (
            SELECT l.id_producto,
                   l.id AS id_compra_linea,
                   l.cantidad AS cantidad_linea,
                   sum(rl.cantidad_recibida) AS recibida,
                   min(r.created_at) AS fecha
              FROM public.fdi_dat_compra_linea l
              JOIN public.fdi_dat_compra_recepcion_linea rl ON rl.id_compra_linea = l.id
              JOIN public.fdi_dat_compra_recepcion r ON r.id = rl.id_compra_recepcion
              JOIN vendido vd ON vd.id_producto = l.id_producto
              LEFT JOIN LATERAL (
                  SELECT eo.estado
                    FROM public.app_dat_estado_operacion eo
                   WHERE eo.id_operacion = r.id_operacion
                   ORDER BY eo.id DESC
                   LIMIT 1
              ) est ON true
             WHERE l.id_tienda = p_id_tienda
               AND COALESCE(est.estado, 0) NOT IN (3, 4)
             GROUP BY l.id, l.id_producto, l.cantidad
            HAVING sum(rl.cantidad_recibida) > 0
        ),
        orden AS (
            SELECT ln.id_producto,
                   ln.id_compra_linea,
                   ln.cantidad_linea,
                   ln.recibida,
                   sum(ln.recibida) OVER (
                       PARTITION BY ln.id_producto
                       ORDER BY ln.fecha NULLS LAST, ln.id_compra_linea
                       ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
                   ) AS cum_fin,
                   COALESCE(pr.cantidad, 0) AS previo,
                   vd.cantidad AS pedido
              FROM lineas ln
              JOIN vendido vd ON vd.id_producto = ln.id_producto
              LEFT JOIN previo pr ON pr.id_producto = ln.id_producto
        ),
        asignado AS (
            SELECT o.id_producto,
                   o.id_compra_linea,
                   o.cantidad_linea,
                   GREATEST(
                       0,
                       GREATEST(0, LEAST(o.cum_fin, o.previo + o.pedido) - (o.cum_fin - o.recibida))
                       - GREATEST(0, LEAST(o.cum_fin, o.previo) - (o.cum_fin - o.recibida))
                   ) AS qty
              FROM orden o
        )
        SELECT a.id_producto, a.id_compra_linea, a.cantidad_linea, a.qty
          FROM asignado a
         WHERE a.qty > 0
         ORDER BY a.id_producto, a.id_compra_linea
    LOOP
        v_consumo := v_consumo || jsonb_build_array(jsonb_build_object(
            'id_producto', v_ln.id_producto,
            'id_compra_linea', v_ln.id_compra_linea,
            'cantidad', v_ln.qty
        ));

        SELECT array_agg(s.id_aporte ORDER BY s.rn),
               array_agg(s.id_pago ORDER BY s.rn),
               array_agg(s.id_inversor ORDER BY s.rn),
               array_agg(s.inversor ORDER BY s.rn),
               array_agg(s.via ORDER BY s.rn),
               array_agg(s.moneda ORDER BY s.rn),
               array_agg(s.pendiente ORDER BY s.rn),
               array_agg(round(v_ln.qty * s.aporte_linea / s.cantidad_linea, 2) ORDER BY s.rn),
               round(v_ln.qty * sum(s.aporte_linea) / max(s.cantidad_linea), 2)
          INTO v_aportes, v_pagos, v_inv, v_nombres, v_vias, v_monedas, v_pend, v_bases, v_obj
          FROM (
              SELECT p.id_aporte, p.id_pago, p.id_inversor, p.inversor, p.via, p.moneda,
                     p.aporte_linea, p.cantidad_linea, p.pendiente,
                     row_number() OVER (
                         ORDER BY p.monto_eq_total DESC, p.via, COALESCE(p.id_aporte, p.id_pago)
                     ) AS rn
                FROM public.fdi_v_capital_pendiente p
               WHERE p.id_compra_linea = v_ln.id_compra_linea
                 AND p.id_tienda = p_id_tienda
                 AND p.pendiente > 0
          ) s;

        IF v_bases IS NULL THEN
            CONTINUE;
        END IF;
        v_bases := public.fn_fdi_aplicar_remanente(v_bases, v_obj, 1);

        FOR i IN 1 .. cardinality(v_bases) LOOP
            v_monto := LEAST(GREATEST(COALESCE(v_bases[i], 0), 0), COALESCE(v_pend[i], 0));
            IF v_monto <= 0 THEN
                CONTINUE;
            END IF;
            v_out := v_out || jsonb_build_array(jsonb_build_object(
                'id_producto', v_ln.id_producto,
                'id_compra_linea', v_ln.id_compra_linea,
                'cantidad', v_ln.qty,
                'id_inversor', v_inv[i],
                'nombre', v_nombres[i],
                'via', v_vias[i],
                'id_aporte', v_aportes[i],
                'id_pago', v_pagos[i],
                'moneda', v_monedas[i],
                'monto', v_monto,
                'pendiente', v_pend[i]
            ));
        END LOOP;
    END LOOP;

    RETURN jsonb_build_object('filas', v_out, 'consumo', v_consumo);
END;
$function$;
