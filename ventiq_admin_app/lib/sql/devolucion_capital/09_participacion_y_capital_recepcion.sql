-- ============================================================================
-- 09_participacion_y_capital_recepcion.sql
-- Plan: costos-recepcion-retorno-capital.md (§4.4, 6.3)
--
-- 1) Devolución puede ligarse a fdi_dat_recepcion_costo_fuente (sin aporte/pago).
-- 2) fn_fdi_participacion_producto: desglose compra / recepción.
-- 3) fn_fdi_capital_a_devolver: también capital de costos de recepción.
-- 4) fn_fdi_registrar_devolucion_capital: escribe tipo_origen y fuente.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) Fuente de costo en devoluciones
-- ---------------------------------------------------------------------------
ALTER TABLE public.fdi_dat_inversor_devolucion
    ADD COLUMN IF NOT EXISTS id_recepcion_costo_fuente bigint
        REFERENCES public.fdi_dat_recepcion_costo_fuente(id);

COMMENT ON COLUMN public.fdi_dat_inversor_devolucion.id_recepcion_costo_fuente IS
    'Cuando tipo_origen=costo_recepcion: tramo de fdi_dat_recepcion_costo_fuente. Aporte y pago quedan NULL.';

ALTER TABLE public.fdi_dat_inversor_devolucion
    DROP CONSTRAINT IF EXISTS fdi_dat_inversor_devolucion_check;

ALTER TABLE public.fdi_dat_inversor_devolucion
    ADD CONSTRAINT fdi_dat_inversor_devolucion_fuente_check
    CHECK (
        (
            tipo_origen IN ('venta', 'merma')
            AND id_recepcion_costo_fuente IS NULL
            AND ((id_aporte IS NULL) <> (id_pago IS NULL))
        )
        OR (
            tipo_origen = 'costo_recepcion'
            AND id_aporte IS NULL
            AND id_pago IS NULL
            AND id_recepcion_costo_fuente IS NOT NULL
        )
    );

CREATE UNIQUE INDEX IF NOT EXISTS uq_fdi_devolucion_costo_fuente_origen
    ON public.fdi_dat_inversor_devolucion (id_liquidacion, id_recepcion_costo_fuente)
    WHERE id_recepcion_costo_fuente IS NOT NULL;

-- Vista: exponer la columna nueva
DROP VIEW IF EXISTS public.fdi_v_devolucion_capital;
CREATE VIEW public.fdi_v_devolucion_capital
WITH (security_invoker = true) AS
SELECT d.id,
       d.id_tienda,
       d.id_liquidacion,
       d.id_detalle,
       d.id_inversor,
       i.nombre AS inversor,
       d.nombre_snapshot,
       d.id_aporte,
       d.id_pago,
       d.id_recepcion_costo_fuente,
       d.id_compra_linea,
       d.isotanque,
       d.moneda,
       d.monto,
       d.cantidad,
       d.tipo_origen,
       d.destino,
       d.id_cuenta,
       d.id_medio_pago,
       d.id_movimiento,
       d.moneda_entregada,
       d.tasa_entrega,
       d.pagado_at,
       d.pagado_por,
       d.referencia_pago,
       d.created_at,
       l.fecha_desde,
       l.fecha_hasta,
       lc.id_producto
  FROM public.fdi_dat_inversor_devolucion d
  JOIN public.fdi_dat_liquidacion l ON l.id = d.id_liquidacion
  LEFT JOIN public.fdi_dat_inversor i
    ON i.id = d.id_inversor AND i.id_tienda = d.id_tienda
  LEFT JOIN public.fdi_dat_liquidacion_combustible lc
    ON lc.id_liquidacion = d.id_liquidacion;

COMMENT ON VIEW public.fdi_v_devolucion_capital IS
    'Devoluciones de capital (venta, merma o costo_recepcion), con inversor, periodo y destino.';

REVOKE ALL ON public.fdi_v_devolucion_capital FROM PUBLIC;
GRANT SELECT ON public.fdi_v_devolucion_capital TO anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2) Participación: compra + costos de recepción
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_participacion_producto(
    p_id_tienda   bigint,
    p_id_producto bigint
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_combustible boolean;
    v_resultado   jsonb;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(pr.es_combustible, false)
      INTO v_combustible
      FROM public.app_dat_producto pr
     WHERE pr.id = p_id_producto
       AND pr.id_tienda = p_id_tienda;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Producto % no encontrado en la tienda %', p_id_producto, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    WITH ventas AS (
        SELECT COALESCE(sum(ep.cantidad), 0) AS cantidad
          FROM public.app_dat_operaciones o
          JOIN public.app_dat_operacion_venta ov
            ON ov.id_operacion = o.id AND ov.es_pagada = true
          JOIN public.app_nom_tipo_operacion t
            ON t.id = o.id_tipo_operacion AND lower(t.denominacion) = 'venta'
          JOIN LATERAL (
              SELECT eo.estado
                FROM public.app_dat_estado_operacion eo
               WHERE eo.id_operacion = o.id
               ORDER BY eo.id DESC
               LIMIT 1
          ) e ON true
          JOIN public.app_dat_extraccion_productos ep
            ON ep.id_operacion = o.id AND ep.id_producto = p_id_producto
         WHERE o.id_tienda = p_id_tienda
           AND e.estado = 2
           AND NOT v_combustible
    ),
    recibidas AS (
        SELECT l.id AS id_compra_linea,
               NULLIF(btrim(l.isotanque), '') AS isotanque,
               l.cantidad AS cantidad_linea,
               sum(rl.cantidad_recibida) AS recibida,
               min(r.created_at) AS fecha
          FROM public.fdi_dat_compra_linea l
          JOIN public.fdi_dat_compra_recepcion_linea rl ON rl.id_compra_linea = l.id
          JOIN public.fdi_dat_compra_recepcion r ON r.id = rl.id_compra_recepcion
          LEFT JOIN LATERAL (
              SELECT eo.estado
                FROM public.app_dat_estado_operacion eo
               WHERE eo.id_operacion = r.id_operacion
               ORDER BY eo.id DESC
               LIMIT 1
          ) e ON true
         WHERE l.id_tienda = p_id_tienda
           AND l.id_producto = p_id_producto
           AND NOT v_combustible
           AND COALESCE(e.estado, 0) NOT IN (3, 4)
         GROUP BY l.id, l.isotanque, l.cantidad
        HAVING sum(rl.cantidad_recibida) > 0
    ),
    tanques AS (
        SELECT public.fn_combustible_normalizar(m.isotanque) AS isotanque,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'inicial'), 0) AS inicial,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'merma'), 0) AS merma
          FROM public.fdi_dat_combustible_movimiento m
         WHERE v_combustible
           AND m.id_tienda = p_id_tienda
           AND m.id_producto = p_id_producto
           AND public.fn_combustible_normalizar(m.isotanque) IS NOT NULL
           AND public.fn_combustible_normalizar(m.isotanque) <> 'SIN ASIGNAR'
         GROUP BY 1
    ),
    vendido_tanque AS (
        SELECT f.isotanque, COALESCE(sum(f.cantidad), 0) AS vendido
          FROM public.fn_combustible_asignacion_fifo(
                   p_id_tienda, p_id_producto, NULL, CURRENT_DATE) f
         WHERE v_combustible
         GROUP BY f.isotanque
    ),
    lineas_fuel AS (
        SELECT l.id AS id_compra_linea,
               public.fn_combustible_normalizar(l.isotanque) AS isotanque,
               l.cantidad AS cantidad_linea,
               COALESCE(sum(m.cantidad) FILTER (
                   WHERE m.tipo = 'recepcion'
                     AND COALESCE(e.estado, 0) NOT IN (3, 4)
               ), 0) AS recibida,
               min(m.created_at) FILTER (WHERE m.tipo = 'recepcion') AS fecha
          FROM public.fdi_dat_compra_linea l
          JOIN public.fdi_dat_combustible_movimiento m ON m.id_compra_linea = l.id
          LEFT JOIN LATERAL (
              SELECT eo.estado
                FROM public.app_dat_estado_operacion eo
               WHERE eo.id_operacion = m.id_operacion
               ORDER BY eo.id DESC
               LIMIT 1
          ) e ON true
         WHERE v_combustible
           AND l.id_tienda = p_id_tienda
           AND l.id_producto = p_id_producto
           AND public.fn_combustible_normalizar(l.isotanque) IS NOT NULL
           AND public.fn_combustible_normalizar(l.isotanque) <> 'SIN ASIGNAR'
         GROUP BY l.id, l.isotanque, l.cantidad
        HAVING COALESCE(sum(m.cantidad) FILTER (
                   WHERE m.tipo = 'recepcion'
                     AND COALESCE(e.estado, 0) NOT IN (3, 4)
               ), 0) > 0
    ),
    pool AS (
        SELECT r.id_compra_linea,
               NULL::text AS isotanque,
               r.cantidad_linea,
               r.recibida,
               r.fecha,
               (SELECT v.cantidad FROM ventas v) AS consumo_pool,
               0::numeric AS inicial
          FROM recibidas r
         WHERE NOT v_combustible
        UNION ALL
        SELECT lf.id_compra_linea,
               lf.isotanque,
               lf.cantidad_linea,
               lf.recibida,
               lf.fecha,
               COALESCE(vt.vendido, 0) + COALESCE(tq.merma, 0),
               COALESCE(tq.inicial, 0)
          FROM lineas_fuel lf
          LEFT JOIN vendido_tanque vt ON vt.isotanque = lf.isotanque
          LEFT JOIN tanques tq ON tq.isotanque = lf.isotanque
    ),
    orden AS (
        SELECT p.*,
               sum(p.recibida) OVER (
                   PARTITION BY p.isotanque
                   ORDER BY p.fecha, p.id_compra_linea
                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
               ) AS cum_fin
          FROM pool p
    ),
    resto AS (
        SELECT o.id_compra_linea,
               o.isotanque,
               o.cantidad_linea,
               o.recibida,
               GREATEST(
                   0,
                   LEAST(o.cum_fin, GREATEST(o.consumo_pool - o.inicial, 0))
                   - (o.cum_fin - o.recibida)
               ) AS consumida
          FROM orden o
    ),
    vivo AS (
        SELECT r.id_compra_linea,
               r.isotanque,
               r.cantidad_linea,
               r.recibida,
               r.consumida,
               r.recibida - r.consumida AS restante
          FROM resto r
    ),
    detalle AS (
        SELECT v.id_compra_linea,
               v.isotanque,
               v.cantidad_linea,
               v.recibida,
               v.consumida,
               v.restante,
               al.via,
               al.id_aporte,
               al.id_pago,
               al.id_inversor,
               i.nombre AS inversor,
               al.moneda,
               al.moneda_total,
               al.tasa_a_total,
               al.aporte_linea,
               al.costo_linea,
               CASE
                   WHEN v.restante <= 0 OR v.cantidad_linea = 0 OR al.costo_linea = 0 THEN 0
                   ELSE round(v.restante * al.aporte_linea / al.costo_linea, 4)
               END AS unidades,
               CASE
                   WHEN v.restante <= 0 OR v.cantidad_linea = 0 THEN 0
                   ELSE round(v.restante / v.cantidad_linea * al.aporte_linea, 2)
               END AS equivalente_compra,
               0::numeric AS equivalente_recepcion
          FROM vivo v
          JOIN public.fdi_v_aporte_linea al ON al.id_compra_linea = v.id_compra_linea
          JOIN public.fdi_dat_inversor i
            ON i.id = al.id_inversor AND i.id_tienda = al.id_tienda
    ),
    detalle_rx AS (
        SELECT v.id_compra_linea,
               v.isotanque,
               v.cantidad_linea,
               v.recibida,
               v.consumida,
               v.restante,
               'recepcion'::text AS via,
               NULL::bigint AS id_aporte,
               NULL::bigint AS id_pago,
               p.id_inversor,
               COALESCE(p.inversor, i.nombre) AS inversor,
               p.moneda,
               p.moneda AS moneda_total,
               p.tasa_a_ref AS tasa_a_total,
               p.pendiente AS aporte_linea,
               NULL::numeric AS costo_linea,
               0::numeric AS unidades,
               0::numeric AS equivalente_compra,
               CASE
                   WHEN v.restante <= 0 OR v.recibida <= 0 OR p.pendiente <= 0 THEN 0
                   ELSE LEAST(
                       p.pendiente,
                       round(v.restante / v.recibida * p.pendiente, 2)
                   )
               END AS equivalente_recepcion
          FROM vivo v
          JOIN public.fdi_v_recepcion_costo_pendiente p
            ON p.id_compra_linea = v.id_compra_linea
           AND p.id_tienda = p_id_tienda
           AND p.id_producto = p_id_producto
           AND p.pendiente > 0
          LEFT JOIN public.fdi_dat_inversor i
            ON i.id = p.id_inversor AND i.id_tienda = p.id_tienda
    ),
    detalle_all AS (
        SELECT * FROM detalle
        UNION ALL
        SELECT * FROM detalle_rx WHERE equivalente_recepcion > 0
    ),
    stock AS (
        SELECT COALESCE(sum(v.restante), 0) AS restante
          FROM vivo v
    )
    SELECT jsonb_build_object(
               'id_tienda', p_id_tienda,
               'id_producto', p_id_producto,
               'es_combustible', v_combustible,
               'desglose', CASE WHEN v_combustible THEN 'isotanque' ELSE 'linea' END,
               'stock_restante', (SELECT s.restante FROM stock s),
               'stock_sin_inversor', COALESCE((
                   SELECT sum(GREATEST(
                              COALESCE(tq.inicial, 0)
                              - (COALESCE(vt.vendido, 0) + COALESCE(tq.merma, 0)),
                              0))
                     FROM tanques tq
                     LEFT JOIN vendido_tanque vt ON vt.isotanque = tq.isotanque
               ), 0),
               'filas', COALESCE((
                   SELECT jsonb_agg(
                              jsonb_build_object(
                                  'id_compra_linea', v.id_compra_linea,
                                  'isotanque', v.isotanque,
                                  'cantidad_linea', v.cantidad_linea,
                                  'cantidad_recibida', v.recibida,
                                  'cantidad_consumida', v.consumida,
                                  'cantidad_restante', v.restante,
                                  'inversores', COALESCE((
                                      SELECT jsonb_agg(jsonb_build_object(
                                                 'id_inversor', q.id_inversor,
                                                 'nombre', q.inversor,
                                                 'via', q.via,
                                                 'id_aporte', q.id_aporte,
                                                 'id_pago', q.id_pago,
                                                 'moneda', q.moneda,
                                                 'moneda_total', q.moneda_total,
                                                 'unidades', q.unidades,
                                                 'pct_linea', CASE WHEN v.restante > 0 AND q.unidades > 0
                                                      THEN round(q.unidades / v.restante * 100, 2)
                                                      ELSE 0 END,
                                                 'equivalente_compra', q.equivalente_compra,
                                                 'equivalente_recepcion', q.equivalente_recepcion,
                                                 'equivalente', q.equivalente_compra + q.equivalente_recepcion
                                             ) ORDER BY (q.equivalente_compra + q.equivalente_recepcion) DESC,
                                                       q.unidades DESC, q.id_inversor)
                                        FROM detalle_all q
                                       WHERE q.id_compra_linea = v.id_compra_linea
                                  ), '[]'::jsonb)
                              )
                              ORDER BY v.isotanque NULLS LAST, v.id_compra_linea
                          )
                     FROM vivo v
               ), '[]'::jsonb),
               'por_inversor', COALESCE((
                   SELECT jsonb_agg(jsonb_build_object(
                              'id_inversor', g.id_inversor,
                              'nombre', g.inversor,
                              'unidades', g.unidades,
                              'pct_stock', CASE WHEN (SELECT s.restante FROM stock s) > 0
                                   THEN round(g.unidades / (SELECT s.restante FROM stock s) * 100, 2)
                                   ELSE 0 END,
                              'equivalentes_compra', g.eq_compra,
                              'equivalentes_recepcion', g.eq_recepcion,
                              'equivalentes', g.eq_total
                          ) ORDER BY g.unidades DESC, g.id_inversor)
                     FROM (
                       SELECT d.id_inversor,
                              max(d.inversor) AS inversor,
                              round(sum(d.unidades), 4) AS unidades,
                              (
                                SELECT COALESCE(jsonb_agg(jsonb_build_object(
                                           'moneda', e.moneda,
                                           'monto', e.monto
                                       ) ORDER BY e.moneda), '[]'::jsonb)
                                  FROM (
                                      SELECT z.moneda_total AS moneda,
                                             round(sum(z.equivalente_compra), 2) AS monto
                                        FROM detalle_all z
                                       WHERE z.id_inversor = d.id_inversor
                                         AND z.equivalente_compra > 0
                                       GROUP BY z.moneda_total
                                  ) e
                              ) AS eq_compra,
                              (
                                SELECT COALESCE(jsonb_agg(jsonb_build_object(
                                           'moneda', e.moneda,
                                           'monto', e.monto
                                       ) ORDER BY e.moneda), '[]'::jsonb)
                                  FROM (
                                      SELECT z.moneda_total AS moneda,
                                             round(sum(z.equivalente_recepcion), 2) AS monto
                                        FROM detalle_all z
                                       WHERE z.id_inversor = d.id_inversor
                                         AND z.equivalente_recepcion > 0
                                       GROUP BY z.moneda_total
                                  ) e
                              ) AS eq_recepcion,
                              (
                                SELECT COALESCE(jsonb_agg(jsonb_build_object(
                                           'moneda', e.moneda,
                                           'monto', e.monto
                                       ) ORDER BY e.moneda), '[]'::jsonb)
                                  FROM (
                                      SELECT z.moneda_total AS moneda,
                                             round(sum(z.equivalente_compra + z.equivalente_recepcion), 2) AS monto
                                        FROM detalle_all z
                                       WHERE z.id_inversor = d.id_inversor
                                       GROUP BY z.moneda_total
                                      HAVING round(sum(z.equivalente_compra + z.equivalente_recepcion), 2) > 0
                                  ) e
                              ) AS eq_total
                         FROM detalle_all d
                        GROUP BY d.id_inversor
                     ) g
               ), '[]'::jsonb)
           )
      INTO v_resultado;

    RETURN v_resultado;
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_participacion_producto(bigint, bigint) IS
    'Participación vigente por producto: restante × aporte de compra + prorrateo de costos de recepción pendientes. Combustible por isotanque; resto por línea.';

REVOKE ALL ON FUNCTION public.fn_fdi_participacion_producto(bigint, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_fdi_participacion_producto(bigint, bigint)
    TO anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3) Capital a devolver: venta (compra) + costos de recepción
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_capital_a_devolver(
    p_id_tienda            bigint,
    p_id_producto          bigint,
    p_isotanque            text,
    p_cantidad             numeric,
    p_excluir_liquidacion  bigint DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_iso    text := public.fn_combustible_normalizar(p_isotanque);
    v_out    jsonb := '[]'::jsonb;
    v_ln     record;
    v_aportes bigint[];
    v_pagos  bigint[];
    v_inv    bigint[];
    v_nombres text[];
    v_vias   text[];
    v_monedas text[];
    v_pend   numeric[];
    v_bases  numeric[];
    v_obj    numeric;
    v_monto  numeric;
    i        integer;
    v_rx     record;
    v_rx_monto numeric;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;
    IF v_iso IS NULL OR COALESCE(p_cantidad, 0) <= 0 THEN
        RETURN v_out;
    END IF;

    FOR v_ln IN
        WITH mov AS (
            SELECT COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'inicial'), 0) AS inicial,
                   COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'merma'), 0) AS merma
              FROM public.fdi_dat_combustible_movimiento m
             WHERE m.id_tienda = p_id_tienda
               AND m.id_producto = p_id_producto
               AND public.fn_combustible_normalizar(m.isotanque) = v_iso
        ),
        prev AS (
            SELECT COALESCE(sum(v.cantidad), 0) AS ventas
              FROM public.fdi_dat_combustible_venta v
             WHERE v.id_tienda = p_id_tienda
               AND v.id_producto = p_id_producto
               AND v.isotanque = v_iso
               AND v.id_liquidacion IS NOT NULL
               AND (p_excluir_liquidacion IS NULL
                    OR v.id_liquidacion <> p_excluir_liquidacion)
        ),
        lineas AS (
            SELECT l.id AS id_compra_linea,
                   l.cantidad AS cantidad_linea,
                   COALESCE(sum(m.cantidad) FILTER (
                       WHERE m.tipo = 'recepcion'
                         AND COALESCE(e.estado, 0) NOT IN (3, 4)
                   ), 0) AS recibida,
                   min(m.created_at) FILTER (WHERE m.tipo = 'recepcion') AS fecha
              FROM public.fdi_dat_compra_linea l
              JOIN public.fdi_dat_combustible_movimiento m ON m.id_compra_linea = l.id
              LEFT JOIN LATERAL (
                  SELECT eo.estado
                    FROM public.app_dat_estado_operacion eo
                   WHERE eo.id_operacion = m.id_operacion
                   ORDER BY eo.id DESC
                   LIMIT 1
              ) e ON true
             WHERE l.id_tienda = p_id_tienda
               AND l.id_producto = p_id_producto
               AND public.fn_combustible_normalizar(l.isotanque) = v_iso
             GROUP BY l.id, l.cantidad
            HAVING COALESCE(sum(m.cantidad) FILTER (
                       WHERE m.tipo = 'recepcion'
                         AND COALESCE(e.estado, 0) NOT IN (3, 4)
                   ), 0) > 0
        ),
        orden AS (
            SELECT ln.id_compra_linea,
                   ln.cantidad_linea,
                   ln.recibida,
                   sum(ln.recibida) OVER (
                       ORDER BY ln.fecha NULLS LAST, ln.id_compra_linea
                       ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
                   ) AS cum_fin,
                   (SELECT mv.merma + pr.ventas FROM mov mv CROSS JOIN prev pr) AS previo,
                   (SELECT mv.inicial FROM mov mv) AS inicial
              FROM lineas ln
        ),
        asignado AS (
            SELECT o.id_compra_linea,
                   o.cantidad_linea,
                   o.recibida,
                   GREATEST(
                       0,
                       GREATEST(0, LEAST(o.cum_fin, GREATEST(o.previo + p_cantidad - o.inicial, 0))
                                    - (o.cum_fin - o.recibida))
                       - GREATEST(0, LEAST(o.cum_fin, GREATEST(o.previo - o.inicial, 0))
                                      - (o.cum_fin - o.recibida))
                   ) AS qty
              FROM orden o
        )
        SELECT a.id_compra_linea, a.cantidad_linea, a.recibida, a.qty
          FROM asignado a
         WHERE a.qty > 0
         ORDER BY a.id_compra_linea
    LOOP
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

        IF v_bases IS NOT NULL THEN
            v_bases := public.fn_fdi_aplicar_remanente(v_bases, v_obj, 1);
            FOR i IN 1 .. cardinality(v_bases) LOOP
                v_monto := LEAST(GREATEST(COALESCE(v_bases[i], 0), 0), COALESCE(v_pend[i], 0));
                IF v_monto <= 0 THEN
                    CONTINUE;
                END IF;
                v_out := v_out || jsonb_build_array(jsonb_build_object(
                    'id_compra_linea', v_ln.id_compra_linea,
                    'cantidad', v_ln.qty,
                    'id_inversor', v_inv[i],
                    'nombre', v_nombres[i],
                    'via', v_vias[i],
                    'id_aporte', v_aportes[i],
                    'id_pago', v_pagos[i],
                    'id_recepcion_costo_fuente', NULL,
                    'moneda', v_monedas[i],
                    'monto', v_monto,
                    'pendiente', v_pend[i],
                    'tipo_origen', 'venta'
                ));
            END LOOP;
        END IF;

        -- Costos adicionales de recepción atribuibles a las unidades vendidas
        FOR v_rx IN
            SELECT p.id_fuente,
                   p.id_inversor,
                   p.inversor,
                   p.moneda,
                   p.pendiente,
                   p.monto_eq_ref,
                   p.id_cuenta
              FROM public.fdi_v_recepcion_costo_pendiente p
             WHERE p.id_tienda = p_id_tienda
               AND p.id_producto = p_id_producto
               AND p.id_compra_linea = v_ln.id_compra_linea
               AND p.pendiente > 0
             ORDER BY p.id_fuente
        LOOP
            IF v_ln.recibida <= 0 THEN
                CONTINUE;
            END IF;
            v_rx_monto := LEAST(
                v_rx.pendiente,
                round(v_ln.qty / v_ln.recibida * v_rx.pendiente, 2)
            );
            IF v_rx_monto <= 0 THEN
                CONTINUE;
            END IF;
            v_out := v_out || jsonb_build_array(jsonb_build_object(
                'id_compra_linea', v_ln.id_compra_linea,
                'cantidad', v_ln.qty,
                'id_inversor', v_rx.id_inversor,
                'nombre', v_rx.inversor,
                'via', 'recepcion',
                'id_aporte', NULL,
                'id_pago', NULL,
                'id_recepcion_costo_fuente', v_rx.id_fuente,
                'moneda', v_rx.moneda,
                'monto', v_rx_monto,
                'pendiente', v_rx.pendiente,
                'tipo_origen', 'costo_recepcion'
            ));
        END LOOP;
    END LOOP;

    RETURN v_out;
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_capital_a_devolver(bigint, bigint, text, numeric, bigint) IS
    'Capital a devolver por litros del isotanque: compra (venta) + costos de recepción pendientes. Solo lectura.';

REVOKE ALL ON FUNCTION public.fn_fdi_capital_a_devolver(bigint, bigint, text, numeric, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_fdi_capital_a_devolver(bigint, bigint, text, numeric, bigint)
    TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4) Registrar: respeta tipo_origen y id_recepcion_costo_fuente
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
    v_tipo    text;
    v_aporte  bigint;
    v_pago    bigint;
    v_fuente  bigint;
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
           AND d.tipo_origen IN ('venta', 'costo_recepcion')
    ) THEN
        RETURN COALESCE((
            SELECT jsonb_agg(to_jsonb(v) ORDER BY v.id)
              FROM public.fdi_v_devolucion_capital v
             WHERE v.id_liquidacion = p_id_liquidacion
               AND v.tipo_origen IN ('venta', 'costo_recepcion')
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
        v_tipo := COALESCE(NULLIF(v_fila->>'tipo_origen', ''), 'venta');
        v_aporte := NULLIF(v_fila->>'id_aporte', '')::bigint;
        v_pago := NULLIF(v_fila->>'id_pago', '')::bigint;
        v_fuente := NULLIF(v_fila->>'id_recepcion_costo_fuente', '')::bigint;

        IF v_tipo = 'costo_recepcion' THEN
            v_aporte := NULL;
            v_pago := NULL;
            IF v_fuente IS NULL THEN
                RAISE EXCEPTION 'COSTO_RECEPCION_FUENTE: falta id_recepcion_costo_fuente'
                    USING ERRCODE = '22023';
            END IF;
        END IF;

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
                p_observacion := CASE WHEN v_tipo = 'costo_recepcion'
                    THEN 'Capital de costo de recepción · ' || v_iso
                    ELSE 'Devolución de capital del isotanque ' || v_iso END);
        ELSE
            v_cuenta := NULL;
            v_medio := NULL;
        END IF;

        INSERT INTO public.fdi_dat_inversor_devolucion (
            id_tienda, id_liquidacion, id_detalle, id_inversor,
            id_aporte, id_pago, id_recepcion_costo_fuente, id_compra_linea,
            isotanque, moneda, monto, cantidad, tipo_origen,
            destino, id_cuenta, id_medio_pago, id_movimiento,
            pagado_at, pagado_por, nombre_snapshot, created_by
        ) VALUES (
            p_id_tienda, p_id_liquidacion, v_detalle, (v_fila->>'id_inversor')::bigint,
            v_aporte, v_pago, v_fuente, (v_fila->>'id_compra_linea')::bigint,
            v_iso, v_fila->>'moneda',
            (v_fila->>'monto')::numeric, (v_fila->>'cantidad')::numeric, v_tipo,
            v_dest, v_cuenta, v_medio, v_mov,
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
           AND v.tipo_origen IN ('venta', 'costo_recepcion')
    ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_fdi_registrar_devolucion_capital(bigint,bigint,text,bigint,numeric,jsonb)
    FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION public.fn_fdi_registrar_devolucion_capital(bigint,bigint,text,bigint,numeric,jsonb) IS
    'Escribe capital de venta y de costos de recepción. Merma va en fn_fdi_registrar_devolucion_merma.';

DO $chk$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'fdi_dat_inversor_devolucion'
           AND column_name = 'id_recepcion_costo_fuente'
    ) THEN
        RAISE EXCEPTION '09: falta id_recepcion_costo_fuente';
    END IF;
    IF position('equivalente_recepcion' IN
         pg_get_functiondef('public.fn_fdi_participacion_producto(bigint,bigint)'::regprocedure)
       ) = 0 THEN
        RAISE EXCEPTION '09: participación sin equivalente_recepcion';
    END IF;
    IF position('costo_recepcion' IN
         pg_get_functiondef('public.fn_fdi_capital_a_devolver(bigint,bigint,text,numeric,bigint)'::regprocedure)
       ) = 0 THEN
        RAISE EXCEPTION '09: capital_a_devolver sin costo_recepcion';
    END IF;
END;
$chk$;
