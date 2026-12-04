-- ============================================================================
-- 02_participacion.sql — fase 2 (D5, D6, D8, D11)
--
-- Vista fdi_v_aporte_linea: cada fuente de capital (aporte directo o pago
-- desde una cuenta de inversor) se reparte entre las líneas de su compra
-- según el costo de la línea. El redondeo a centavos cierra contra el costo
-- financiado de la línea; la diferencia, explícita en remanente_centavos,
-- se suma a la fuente mayor (monto equivalente, y a igual monto la vía
-- 'aporte' antes que 'cuenta', y luego el id menor).
--
-- fn_fdi_participacion_producto: lo que queda de cada línea, en la unidad de
-- la línea. Combustible: el tanque consume primero la existencia inicial y
-- después las líneas por fecha de recepción (desempate id_compra_linea);
-- vendido sale del FIFO del sub-libro y la merma entra en el mismo consumo.
-- El resto: las ventas pagadas y completadas (estado 2) consumen las líneas
-- recibidas de la más antigua. No se congela: eso es de la liquidación.
--
-- newa. ROLLBACK: 02_participacion_rollback.sql
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF to_regclass('public.fdi_dat_compra_aporte') IS NULL
       OR to_regclass('public.fdi_dat_compra_pago') IS NULL
       OR to_regclass('public.fdi_dat_compra_linea') IS NULL
       OR to_regclass('public.fdi_dat_cuenta') IS NULL THEN
        RAISE EXCEPTION 'Faltan tablas de compra, aporte, pago o cuenta';
    END IF;
    IF to_regprocedure('public.fn_combustible_asignacion_fifo(bigint,bigint,date,date)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_combustible_asignacion_fifo';
    END IF;
    IF to_regprocedure('public.fn_user_can_read_tienda(bigint)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_user_can_read_tienda';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = 'fdi_dat_cuenta'
           AND column_name = 'id_inversor' AND is_nullable = 'NO'
    ) THEN
        RAISE EXCEPTION 'La fase 1 no está aplicada: fdi_dat_cuenta.id_inversor';
    END IF;
END;
$pre$;

CREATE OR REPLACE FUNCTION public.fn_fdi_aplicar_remanente(
    p_bases    numeric[],
    p_objetivo numeric,
    p_indice   integer
) RETURNS numeric[]
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $function$
DECLARE
    v      numeric[] := p_bases;
    v_sum  numeric;
    v_delta numeric;
BEGIN
    IF p_bases IS NULL OR cardinality(p_bases) = 0 THEN
        RETURN p_bases;
    END IF;
    IF p_indice IS NULL OR p_indice < 1 OR p_indice > cardinality(p_bases) THEN
        RAISE EXCEPTION 'El aporte mayor queda fuera del reparto (índice %)', p_indice
            USING ERRCODE = '22023';
    END IF;
    SELECT COALESCE(sum(x), 0) INTO v_sum FROM unnest(p_bases) AS t(x);
    v_delta := round(COALESCE(p_objetivo, 0) - v_sum, 2);
    v[p_indice] := round(COALESCE(v[p_indice], 0) + v_delta, 2);
    RETURN v;
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_aplicar_remanente(numeric[], numeric, integer) IS
    'Suma (objetivo − Σ bases) al elemento p_indice. El índice 1 es el aporte mayor del orden de la vista. El remanente queda en ese elemento, no se reparte en silencio.';

REVOKE ALL ON FUNCTION public.fn_fdi_aplicar_remanente(numeric[], numeric, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_fdi_aplicar_remanente(numeric[], numeric, integer)
    TO anon, authenticated, service_role;

DROP VIEW IF EXISTS public.fdi_v_aporte_linea;

CREATE VIEW public.fdi_v_aporte_linea
WITH (security_invoker = true) AS
WITH fuentes AS (
    SELECT 'aporte'::text AS via,
           a.id AS id_fuente,
           a.id AS id_aporte,
           NULL::bigint AS id_pago,
           a.id_compra,
           a.id_tienda,
           a.id_inversor,
           a.moneda,
           a.tasa_a_total,
           a.monto_eq_total
      FROM public.fdi_dat_compra_aporte a
     WHERE a.estado = 'aportado'
       AND a.monto_eq_total > 0
    UNION ALL
    SELECT 'cuenta'::text,
           p.id,
           NULL::bigint,
           p.id,
           p.id_compra,
           p.id_tienda,
           cu.id_inversor,
           p.moneda,
           p.tasa_a_total,
           p.monto_eq_total
      FROM public.fdi_dat_compra_pago p
      JOIN public.fdi_dat_cuenta cu
        ON cu.id = p.id_cuenta AND cu.id_tienda = p.id_tienda
     WHERE p.origen = 'fondo'
       AND p.monto_eq_total > 0
),
totales AS (
    SELECT f.id_compra, sum(f.monto_eq_total) AS suma_fuentes
      FROM fuentes f
     GROUP BY f.id_compra
),
lineas AS (
    SELECT l.id AS id_compra_linea,
           l.id_compra,
           l.id_tienda,
           l.id_producto,
           l.cantidad,
           l.costo_linea,
           NULLIF(btrim(l.isotanque), '') AS isotanque,
           c.total_financiado,
           c.moneda_total,
           c.modo_liquidacion
      FROM public.fdi_dat_compra_linea l
      JOIN public.fdi_dat_compra c ON c.id = l.id_compra
     WHERE c.total_financiado > 0
       AND l.cantidad > 0
       AND l.costo_linea > 0
),
pares AS (
    SELECT f.via, f.id_fuente, f.id_aporte, f.id_pago,
           f.id_compra, f.id_tienda, f.id_inversor, f.moneda, f.tasa_a_total,
           f.monto_eq_total,
           l.id_compra_linea, l.id_producto, l.cantidad, l.costo_linea, l.isotanque,
           l.total_financiado, l.moneda_total, l.modo_liquidacion,
           t.suma_fuentes,
           round(f.monto_eq_total * l.costo_linea / l.total_financiado, 2) AS base
      FROM fuentes f
      JOIN lineas l ON l.id_compra = f.id_compra AND l.id_tienda = f.id_tienda
      JOIN totales t ON t.id_compra = f.id_compra
),
marcados AS (
    SELECT p.*,
           row_number() OVER (
               PARTITION BY p.id_compra_linea
               ORDER BY p.monto_eq_total DESC, p.via, p.id_fuente
           ) AS rn,
           sum(p.base) OVER (PARTITION BY p.id_compra_linea) AS suma_bases,
           round(p.costo_linea * p.suma_fuentes / p.total_financiado, 2) AS objetivo
      FROM pares p
)
SELECT m.id_tienda,
       m.id_compra,
       m.id_compra_linea,
       m.id_producto,
       m.isotanque,
       m.modo_liquidacion,
       m.moneda_total,
       m.via,
       m.id_aporte,
       m.id_pago,
       m.id_inversor,
       m.moneda,
       m.tasa_a_total,
       m.monto_eq_total,
       m.costo_linea,
       m.cantidad AS cantidad_linea,
       m.rn = 1 AS es_aporte_mayor,
       CASE WHEN m.rn = 1 THEN round(m.objetivo - m.suma_bases, 2) ELSE 0::numeric END
           AS remanente_centavos,
       rep.reparto[m.rn] AS aporte_linea,
       rep.reparto[m.rn] / m.cantidad AS aporte_unidad
  FROM marcados m
  JOIN LATERAL (
      SELECT public.fn_fdi_aplicar_remanente(
                 (SELECT array_agg(b.base ORDER BY b.rn)
                    FROM marcados b
                   WHERE b.id_compra_linea = m.id_compra_linea),
                 m.objetivo,
                 1) AS reparto
  ) rep ON true;

COMMENT ON VIEW public.fdi_v_aporte_linea IS
    'Capital de cada fuente sobre cada línea: monto_eq × costo_linea / total_financiado, a centavos. remanente_centavos vive solo en es_aporte_mayor y hace cuadrar la línea. Vía aporte = fdi_dat_compra_aporte vigente; vía cuenta = pago origen fondo.';

REVOKE ALL ON public.fdi_v_aporte_linea FROM PUBLIC;
GRANT SELECT ON public.fdi_v_aporte_linea TO anon, authenticated, service_role;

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
               END AS equivalente
          FROM vivo v
          JOIN public.fdi_v_aporte_linea al ON al.id_compra_linea = v.id_compra_linea
          JOIN public.fdi_dat_inversor i
            ON i.id = al.id_inversor AND i.id_tienda = al.id_tienda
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
                                                 'pct_linea', CASE WHEN v.restante > 0
                                                      THEN round(q.unidades / v.restante * 100, 2)
                                                      ELSE 0 END,
                                                 'equivalente', q.equivalente
                                             ) ORDER BY q.unidades DESC, q.id_inversor)
                                        FROM detalle q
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
                              'equivalentes', g.equivalentes
                          ) ORDER BY g.unidades DESC, g.id_inversor)
                     FROM (
                       SELECT d.id_inversor,
                              d.inversor,
                              round(sum(d.unidades), 4) AS unidades,
                              (
                                SELECT COALESCE(jsonb_agg(jsonb_build_object(
                                           'moneda', e.moneda_total,
                                           'monto', e.monto
                                       ) ORDER BY e.moneda_total), '[]'::jsonb)
                                  FROM (
                                      SELECT z.moneda_total, round(sum(z.equivalente), 2) AS monto
                                        FROM detalle z
                                       WHERE z.id_inversor = d.id_inversor
                                       GROUP BY z.moneda_total
                                  ) e
                              ) AS equivalentes
                         FROM detalle d
                        GROUP BY d.id_inversor, d.inversor
                     ) g
               ), '[]'::jsonb)
           )
      INTO v_resultado;

    RETURN v_resultado;
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_participacion_producto(bigint, bigint) IS
    'Participación vigente por producto: restante de cada línea × aporte de la vista. Combustible desglosa por isotanque (FIFO del sub-libro más merma, después de la existencia inicial). El resto desglosa por línea de compra. No congela nada.';

REVOKE ALL ON FUNCTION public.fn_fdi_participacion_producto(bigint, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_fdi_participacion_producto(bigint, bigint)
    TO anon, authenticated, service_role;

DO $fin$
DECLARE
    v numeric[];
BEGIN
    v := public.fn_fdi_aplicar_remanente(ARRAY[3.33, 3.33, 3.33], 10, 1);
    IF v[1] <> 3.34 OR v[2] <> 3.33 OR v[3] <> 3.33 THEN
        RAISE EXCEPTION 'El remanente no cayó en el aporte mayor: %', v;
    END IF;
    v := public.fn_fdi_aplicar_remanente(ARRAY[60, 40], 100, 1);
    IF v[1] <> 60 OR v[2] <> 40 THEN
        RAISE EXCEPTION 'Un reparto exacto no debía mover centavos: %', v;
    END IF;
END;
$fin$;

COMMIT;
