-- ============================================================================
-- 13_capital_en_moneda_venta.sql
--
-- La devolución de capital (tanto en liquidación general como en combustibles
-- por isotanque) se devuelve en la(s) moneda(s) en que se cobraron las ventas
-- del período (CUP, USD, etc.), sin importar la moneda original del aporte.
--
-- El reparto entre inversores respeta el % de participación en la compra/lote.
-- Para descontar el capital pendiente del inversor (en la moneda del aporte),
-- se guarda `monto_equivalente_aporte` y `tasa_venta` calculados con la tasa
-- de la venta (app_dat_pago_venta, con fallback a tasas_conversion si la
-- moneda del aporte no estuvo presente en los pagos del período).
--
-- Filas históricas (monto_equivalente_aporte IS NULL) siguen usando `monto`
-- en fdi_v_capital_pendiente y fdi_v_recepcion_costo_pendiente.
-- ============================================================================

BEGIN;

-- 1. Columnas de auditoría y descuento en moneda del aporte
ALTER TABLE public.fdi_dat_inversor_devolucion
    ADD COLUMN IF NOT EXISTS monto_equivalente_aporte numeric(14,2),
    ADD COLUMN IF NOT EXISTS tasa_venta numeric;

-- Un mismo aporte se devuelve una vez por cada moneda cobrada en la liquidación.
DROP INDEX IF EXISTS public.uq_fdi_devolucion_aporte_origen;
CREATE UNIQUE INDEX uq_fdi_devolucion_aporte_origen
    ON public.fdi_dat_inversor_devolucion (id_liquidacion, id_compra_linea, id_aporte, tipo_origen, moneda)
    WHERE id_aporte IS NOT NULL;

DROP INDEX IF EXISTS public.uq_fdi_devolucion_pago_origen;
CREATE UNIQUE INDEX uq_fdi_devolucion_pago_origen
    ON public.fdi_dat_inversor_devolucion (id_liquidacion, id_compra_linea, id_pago, tipo_origen, moneda)
    WHERE id_pago IS NOT NULL;

DROP INDEX IF EXISTS public.uq_fdi_devolucion_costo_fuente_origen;
CREATE UNIQUE INDEX uq_fdi_devolucion_costo_fuente_origen
    ON public.fdi_dat_inversor_devolucion (id_liquidacion, id_compra_linea, id_recepcion_costo_fuente, moneda)
    WHERE id_recepcion_costo_fuente IS NOT NULL;

-- 2. Vistas de capital pendiente: descontar usando monto_equivalente_aporte
CREATE OR REPLACE VIEW public.fdi_v_capital_pendiente AS
SELECT al.id_tienda,
       al.id_compra,
       al.id_compra_linea,
       al.id_producto,
       public.fn_combustible_normalizar(al.isotanque) AS isotanque,
       al.via,
       al.id_aporte,
       al.id_pago,
       al.id_inversor,
       i.nombre AS inversor,
       al.moneda,
       al.moneda_total,
       al.monto_eq_total,
       al.aporte_linea,
       al.cantidad_linea,
       al.aporte_unidad,
       COALESCE(dev.devuelto, 0::numeric) AS devuelto,
       al.aporte_linea - COALESCE(dev.devuelto, 0::numeric) AS pendiente
  FROM public.fdi_v_aporte_linea al
  LEFT JOIN public.fdi_dat_inversor i
    ON i.id = al.id_inversor AND i.id_tienda = al.id_tienda
  LEFT JOIN (
      SELECT d.id_compra_linea,
             d.id_aporte,
             d.id_pago,
             sum(COALESCE(d.monto_equivalente_aporte, d.monto)) AS devuelto
        FROM public.fdi_dat_inversor_devolucion d
       WHERE d.tipo_origen = ANY (ARRAY['venta'::text, 'merma'::text])
       GROUP BY d.id_compra_linea, d.id_aporte, d.id_pago
  ) dev
    ON dev.id_compra_linea = al.id_compra_linea
   AND NOT dev.id_aporte IS DISTINCT FROM al.id_aporte
   AND NOT dev.id_pago IS DISTINCT FROM al.id_pago;

CREATE OR REPLACE VIEW public.fdi_v_recepcion_costo_pendiente AS
SELECT f.id AS id_fuente,
       f.id_tienda,
       f.id_compra_recepcion,
       f.id_recepcion_producto_costo,
       f.id_recepcion_producto,
       f.id_compra_linea,
       public.fn_combustible_normalizar(cl.isotanque) AS isotanque,
       cl.id_producto,
       f.id_inversor,
       i.nombre AS inversor,
       f.id_cuenta,
       f.moneda,
       f.monto,
       f.tasa_a_ref,
       f.monto_eq_ref,
       COALESCE(dev.devuelto, 0::numeric) AS devuelto,
       f.monto_eq_ref - COALESCE(dev.devuelto, 0::numeric) AS pendiente,
       rpc.monto_usd AS costo_linea_usd,
       rpc.id_tipo_costo,
       rpc.revertido_at
  FROM public.fdi_dat_recepcion_costo_fuente f
  JOIN public.app_dat_recepcion_producto_costo rpc
    ON rpc.id = f.id_recepcion_producto_costo
  LEFT JOIN public.fdi_dat_compra_linea cl ON cl.id = f.id_compra_linea
  LEFT JOIN public.fdi_dat_inversor i
    ON i.id = f.id_inversor AND i.id_tienda = f.id_tienda
  LEFT JOIN (
      SELECT d.id_recepcion_costo_fuente,
             sum(COALESCE(d.monto_equivalente_aporte, d.monto)) AS devuelto
        FROM public.fdi_dat_inversor_devolucion d
       WHERE d.tipo_origen = 'costo_recepcion'::text
         AND d.id_recepcion_costo_fuente IS NOT NULL
       GROUP BY d.id_recepcion_costo_fuente
  ) dev ON dev.id_recepcion_costo_fuente = f.id
 WHERE rpc.revertido_at IS NULL;

-- 3. Helpers para distribución de monedas de venta y tasa a CUP
CREATE OR REPLACE FUNCTION public._fdi_tasa_a_cup(
    p_moneda text,
    p_tasa_usd_venta numeric DEFAULT NULL
)
RETURNS numeric
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_mon text := upper(btrim(COALESCE(p_moneda, 'CUP')));
    v_tasa numeric;
BEGIN
    IF v_mon = 'CUP' THEN
        RETURN 1;
    END IF;
    IF v_mon = 'USD' AND COALESCE(p_tasa_usd_venta, 0) > 0 THEN
        RETURN p_tasa_usd_venta;
    END IF;
    SELECT tc.tasa
      INTO v_tasa
      FROM public.tasas_conversion tc
     WHERE upper(btrim(tc.moneda_origen)) = v_mon
       AND upper(btrim(tc.moneda_destino)) = 'CUP'
       AND tc.tasa > 0
     ORDER BY tc.fecha_actualizacion DESC
     LIMIT 1;
    IF COALESCE(v_tasa, 0) > 0 THEN
        RETURN v_tasa;
    END IF;
    RETURN 1;
END;
$function$;

CREATE OR REPLACE FUNCTION public._fdi_distribucion_monedas_venta(
    p_ops bigint[]
)
RETURNS TABLE (
    moneda text,
    total_nativo numeric,
    total_cup numeric,
    peso numeric,
    tasa_a_cup numeric,
    tasa_usd_venta numeric
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_tasa_usd numeric;
BEGIN
    IF p_ops IS NULL OR cardinality(p_ops) = 0 THEN
        RETURN QUERY SELECT 'CUP'::text, 1::numeric, 1::numeric, 1::numeric, 1::numeric, NULL::numeric;
        RETURN;
    END IF;

    -- Tasa USD ponderada de las propias ventas del período (si hubo pagos con tasa_usd)
    SELECT CASE
               WHEN sum(pv.monto) FILTER (WHERE COALESCE(pv.tasa_usd, 0) > 0) > 0 THEN
                   sum(pv.monto * pv.tasa_usd) FILTER (WHERE COALESCE(pv.tasa_usd, 0) > 0)
                   / sum(pv.monto) FILTER (WHERE COALESCE(pv.tasa_usd, 0) > 0)
               WHEN sum(pv.monto) FILTER (WHERE upper(btrim(pv.moneda)) = 'USD' AND COALESCE(pv.tasa_cambio, 0) > 0) > 0 THEN
                   sum(pv.monto * pv.tasa_cambio) FILTER (WHERE upper(btrim(pv.moneda)) = 'USD' AND COALESCE(pv.tasa_cambio, 0) > 0)
                   / sum(pv.monto) FILTER (WHERE upper(btrim(pv.moneda)) = 'USD' AND COALESCE(pv.tasa_cambio, 0) > 0)
               ELSE NULL
           END
      INTO v_tasa_usd
      FROM public.app_dat_pago_venta pv
     WHERE pv.id_operacion_venta = ANY (p_ops)
       AND pv.monto > 0;

    RETURN QUERY
    WITH pagos AS (
        SELECT upper(btrim(COALESCE(NULLIF(pv.moneda, ''), 'CUP'))) AS mon,
               sum(pv.monto) AS nativo,
               sum(
                   COALESCE(
                       NULLIF(pv.monto_cup_equivalente, 0),
                       CASE
                           WHEN upper(btrim(COALESCE(NULLIF(pv.moneda, ''), 'CUP'))) = 'CUP' THEN pv.monto
                           ELSE pv.monto * COALESCE(NULLIF(pv.tasa_cambio, 0), NULLIF(pv.tasa_usd, 0), 1)
                       END
                   )
               ) AS cup
          FROM public.app_dat_pago_venta pv
         WHERE pv.id_operacion_venta = ANY (p_ops)
           AND pv.monto > 0
         GROUP BY 1
        HAVING sum(pv.monto) > 0
    ),
    tot AS (
        SELECT COALESCE(sum(p.cup), 0) AS total_cup_all FROM pagos p
    )
    SELECT p.mon,
           p.nativo,
           p.cup,
           CASE WHEN t.total_cup_all > 0 THEN p.cup / t.total_cup_all ELSE 0 END AS peso,
           CASE WHEN p.nativo > 0 THEN p.cup / p.nativo ELSE 1 END AS tasa_a_cup,
           v_tasa_usd
      FROM pagos p
     CROSS JOIN tot t
     WHERE p.cup > 0
     ORDER BY p.cup DESC, p.mon;

    IF NOT FOUND THEN
        RETURN QUERY SELECT 'CUP'::text, 1::numeric, 1::numeric, 1::numeric, 1::numeric, v_tasa_usd;
    END IF;
END;
$function$;

-- 4. fn_fdi_capital_general: devuelve capital en la(s) moneda(s) de la venta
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
    v_modo        text := lower(coalesce(nullif(trim(p_modo), ''), 'creacion'));
    v_out         jsonb := '[]'::jsonb;
    v_consumo     jsonb := '[]'::jsonb;
    v_ops         bigint[];
    v_mon_v       text[];
    v_pesos       numeric[];
    v_tasas_cup   numeric[];
    v_tasa_usd    numeric;
    v_ln          record;
    v_aportes     bigint[];
    v_pagos       bigint[];
    v_inv         bigint[];
    v_nombres     text[];
    v_vias        text[];
    v_monedas     text[];
    v_pend        numeric[];
    v_bases       numeric[];
    v_obj         numeric;
    v_monto       numeric;
    v_partes      numeric[];
    v_eq_aporte   numeric;
    v_tasa_ap_cup numeric;
    v_tasa_conv   numeric;
    v_monto_venta numeric;
    i             integer;
    j             integer;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    SELECT array_agg(e.id)
      INTO v_ops
      FROM public._fdi_ops_elegibles(p_id_tienda, p_desde, p_hasta, v_modo) e;

    SELECT array_agg(d.moneda ORDER BY d.total_cup DESC, d.moneda),
           array_agg(d.peso ORDER BY d.total_cup DESC, d.moneda),
           array_agg(d.tasa_a_cup ORDER BY d.total_cup DESC, d.moneda),
           max(d.tasa_usd_venta)
      INTO v_mon_v, v_pesos, v_tasas_cup, v_tasa_usd
      FROM public._fdi_distribucion_monedas_venta(v_ops) d;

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

            -- Repartir v_monto (en moneda del aporte) entre las monedas cobradas en la venta
            SELECT array_agg(round(v_monto * v_pesos[k], 2) ORDER BY k)
              INTO v_partes
              FROM generate_subscripts(v_mon_v, 1) AS k;
            v_partes := public.fn_fdi_aplicar_remanente(v_partes, v_monto, 1);

            v_tasa_ap_cup := public._fdi_tasa_a_cup(v_monedas[i], v_tasa_usd);

            FOR j IN 1 .. cardinality(v_mon_v) LOOP
                v_eq_aporte := GREATEST(COALESCE(v_partes[j], 0), 0);
                IF v_eq_aporte <= 0 THEN
                    CONTINUE;
                END IF;

                IF upper(btrim(v_mon_v[j])) = upper(btrim(v_monedas[i])) THEN
                    v_tasa_conv := 1;
                    v_monto_venta := v_eq_aporte;
                ELSE
                    -- moneda_aporte -> CUP -> moneda_venta usando tasa de la venta
                    v_tasa_conv := v_tasa_ap_cup / NULLIF(v_tasas_cup[j], 0);
                    v_monto_venta := round(v_eq_aporte * COALESCE(v_tasa_conv, 1), 2);
                END IF;

                IF v_monto_venta <= 0 THEN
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
                    'moneda', v_mon_v[j],
                    'monto', v_monto_venta,
                    'moneda_aporte', v_monedas[i],
                    'monto_equivalente_aporte', v_eq_aporte,
                    'tasa_venta', round(COALESCE(v_tasa_conv, 1), 6),
                    'pendiente', v_pend[i]
                ));
            END LOOP;
        END LOOP;
    END LOOP;

    RETURN jsonb_build_object('filas', v_out, 'consumo', v_consumo);
END;
$function$;

-- 5. fn_fdi_capital_a_devolver (combustibles por isotanque) con soporte de monedas de venta
CREATE OR REPLACE FUNCTION public.fn_fdi_capital_a_devolver(
    p_id_tienda bigint,
    p_id_producto bigint,
    p_isotanque text,
    p_cantidad numeric,
    p_excluir_liquidacion bigint DEFAULT NULL::bigint,
    p_ops bigint[] DEFAULT NULL::bigint[]
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_iso         text := public.fn_combustible_normalizar(p_isotanque);
    v_out         jsonb := '[]'::jsonb;
    v_mon_v       text[];
    v_pesos       numeric[];
    v_tasas_cup   numeric[];
    v_tasa_usd    numeric;
    v_ln          record;
    v_aportes     bigint[];
    v_pagos       bigint[];
    v_inv         bigint[];
    v_nombres     text[];
    v_vias        text[];
    v_monedas     text[];
    v_pend        numeric[];
    v_bases       numeric[];
    v_obj         numeric;
    v_monto       numeric;
    v_partes      numeric[];
    v_eq_aporte   numeric;
    v_tasa_ap_cup numeric;
    v_tasa_conv   numeric;
    v_monto_venta numeric;
    i             integer;
    j             integer;
    v_rx          record;
    v_rx_monto    numeric;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;
    IF v_iso IS NULL OR COALESCE(p_cantidad, 0) <= 0 THEN
        RETURN v_out;
    END IF;

    IF p_ops IS NOT NULL AND cardinality(p_ops) > 0 THEN
        SELECT array_agg(d.moneda ORDER BY d.total_cup DESC, d.moneda),
               array_agg(d.peso ORDER BY d.total_cup DESC, d.moneda),
               array_agg(d.tasa_a_cup ORDER BY d.total_cup DESC, d.moneda),
               max(d.tasa_usd_venta)
          INTO v_mon_v, v_pesos, v_tasas_cup, v_tasa_usd
          FROM public._fdi_distribucion_monedas_venta(p_ops) d;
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

                IF v_mon_v IS NULL OR cardinality(v_mon_v) = 0 THEN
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
                        'moneda_aporte', v_monedas[i],
                        'monto_equivalente_aporte', v_monto,
                        'tasa_venta', 1,
                        'pendiente', v_pend[i],
                        'tipo_origen', 'venta'
                    ));
                ELSE
                    SELECT array_agg(round(v_monto * v_pesos[k], 2) ORDER BY k)
                      INTO v_partes
                      FROM generate_subscripts(v_mon_v, 1) AS k;
                    v_partes := public.fn_fdi_aplicar_remanente(v_partes, v_monto, 1);
                    v_tasa_ap_cup := public._fdi_tasa_a_cup(v_monedas[i], v_tasa_usd);

                    FOR j IN 1 .. cardinality(v_mon_v) LOOP
                        v_eq_aporte := GREATEST(COALESCE(v_partes[j], 0), 0);
                        IF v_eq_aporte <= 0 THEN
                            CONTINUE;
                        END IF;
                        IF upper(btrim(v_mon_v[j])) = upper(btrim(v_monedas[i])) THEN
                            v_tasa_conv := 1;
                            v_monto_venta := v_eq_aporte;
                        ELSE
                            v_tasa_conv := v_tasa_ap_cup / NULLIF(v_tasas_cup[j], 0);
                            v_monto_venta := round(v_eq_aporte * COALESCE(v_tasa_conv, 1), 2);
                        END IF;
                        IF v_monto_venta <= 0 THEN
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
                            'moneda', v_mon_v[j],
                            'monto', v_monto_venta,
                            'moneda_aporte', v_monedas[i],
                            'monto_equivalente_aporte', v_eq_aporte,
                            'tasa_venta', round(COALESCE(v_tasa_conv, 1), 6),
                            'pendiente', v_pend[i],
                            'tipo_origen', 'venta'
                        ));
                    END LOOP;
                END IF;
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

            IF v_mon_v IS NULL OR cardinality(v_mon_v) = 0 THEN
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
                    'moneda_aporte', v_rx.moneda,
                    'monto_equivalente_aporte', v_rx_monto,
                    'tasa_venta', 1,
                    'pendiente', v_rx.pendiente,
                    'tipo_origen', 'costo_recepcion'
                ));
            ELSE
                SELECT array_agg(round(v_rx_monto * v_pesos[k], 2) ORDER BY k)
                  INTO v_partes
                  FROM generate_subscripts(v_mon_v, 1) AS k;
                v_partes := public.fn_fdi_aplicar_remanente(v_partes, v_rx_monto, 1);
                v_tasa_ap_cup := public._fdi_tasa_a_cup(v_rx.moneda, v_tasa_usd);

                FOR j IN 1 .. cardinality(v_mon_v) LOOP
                    v_eq_aporte := GREATEST(COALESCE(v_partes[j], 0), 0);
                    IF v_eq_aporte <= 0 THEN
                        CONTINUE;
                    END IF;
                    IF upper(btrim(v_mon_v[j])) = upper(btrim(v_rx.moneda)) THEN
                        v_tasa_conv := 1;
                        v_monto_venta := v_eq_aporte;
                    ELSE
                        v_tasa_conv := v_tasa_ap_cup / NULLIF(v_tasas_cup[j], 0);
                        v_monto_venta := round(v_eq_aporte * COALESCE(v_tasa_conv, 1), 2);
                    END IF;
                    IF v_monto_venta <= 0 THEN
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
                        'moneda', v_mon_v[j],
                        'monto', v_monto_venta,
                        'moneda_aporte', v_rx.moneda,
                        'monto_equivalente_aporte', v_eq_aporte,
                        'tasa_venta', round(COALESCE(v_tasa_conv, 1), 6),
                        'pendiente', v_rx.pendiente,
                        'tipo_origen', 'costo_recepcion'
                    ));
                END LOOP;
            END IF;
        END LOOP;
    END LOOP;

    RETURN v_out;
END;
$function$;

-- 6. Parchear preview de combustible, registrar_devolucion_capital y registrar_devolucion_general
-- para pasar p_ops y guardar monto_equivalente_aporte + tasa_venta.
DO $patch$
DECLARE
    v text;
    v_nueva text;
BEGIN
    -- 6a. Preview de combustible: pasar array de id_operacion_venta a fn_fdi_capital_a_devolver
    v := pg_get_functiondef(
        'public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('array_agg((o->>''id_operacion_venta'')::bigint)' IN v) = 0 THEN
        v_nueva := replace(v,
            E'        v_capital := public.fn_fdi_capital_a_devolver(\n            p_id_tienda, p_id_producto, v_iso, v_litros, NULL);',
            E'        v_capital := public.fn_fdi_capital_a_devolver(\n            p_id_tienda, p_id_producto, v_iso, v_litros, NULL,\n            (SELECT array_agg((o->>''id_operacion_venta'')::bigint) FROM jsonb_array_elements(v_ordenes) o));');
        IF v_nueva = v THEN
            RAISE EXCEPTION '13: no pude parchear fn_fdi_liquidacion_combustible_preview';
        END IF;
        EXECUTE v_nueva;
    END IF;

    -- 6b. fn_fdi_registrar_devolucion_capital: pasar p_ops y guardar monto_equivalente_aporte + tasa_venta
    v := pg_get_functiondef(
        'public.fn_fdi_registrar_devolucion_capital(bigint,bigint,text,bigint,numeric,jsonb)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('monto_equivalente_aporte' IN v) = 0 THEN
        v_nueva := replace(v,
            E'        SELECT value\n          FROM jsonb_array_elements(public.fn_fdi_capital_a_devolver(\n                   p_id_tienda, p_id_producto, v_iso, p_cantidad, p_id_liquidacion))',
            E'        SELECT value\n          FROM jsonb_array_elements(public.fn_fdi_capital_a_devolver(\n                   p_id_tienda, p_id_producto, v_iso, p_cantidad, p_id_liquidacion,\n                   (SELECT array_agg(DISTINCT lo.id_operacion_venta) FROM public.fdi_dat_liquidacion_orden lo WHERE lo.id_liquidacion = p_id_liquidacion)))');

        v_nueva := replace(v_nueva,
            E'            pagado_at, pagado_por, nombre_snapshot, created_by\n        ) VALUES (',
            E'            pagado_at, pagado_por, nombre_snapshot, created_by,\n            monto_equivalente_aporte, tasa_venta\n        ) VALUES (');

        v_nueva := replace(v_nueva,
            E'            COALESCE(v_fila->>''nombre'', ''''),\n            v_uid\n        ) RETURNING id INTO v_id;',
            E'            COALESCE(v_fila->>''nombre'', ''''),\n            v_uid,\n            COALESCE(NULLIF(v_fila->>''monto_equivalente_aporte'', '''')::numeric, (v_fila->>''monto'')::numeric),\n            NULLIF(v_fila->>''tasa_venta'', '''')::numeric\n        ) RETURNING id INTO v_id;');

        IF position('monto_equivalente_aporte' IN v_nueva) = 0 THEN
            RAISE EXCEPTION '13: no pude parchear fn_fdi_registrar_devolucion_capital';
        END IF;
        EXECUTE v_nueva;
    END IF;

    -- 6c. fn_fdi_registrar_devolucion_general: guardar monto_equivalente_aporte + tasa_venta
    v := pg_get_functiondef(
        'public.fn_fdi_registrar_devolucion_general(bigint,bigint,date,date,text,jsonb)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('monto_equivalente_aporte' IN v) = 0 THEN
        v_nueva := replace(v,
            E'            nombre_snapshot, created_by, moneda_entregada, tasa_entrega\n        ) VALUES (',
            E'            nombre_snapshot, created_by, moneda_entregada, tasa_entrega,\n            monto_equivalente_aporte, tasa_venta\n        ) VALUES (');

        v_nueva := replace(v_nueva,
            E'            CASE WHEN v_falta > 0 THEN v_entrega END,\n            CASE WHEN v_falta > 0 THEN v_tasa END\n        );',
            E'            CASE WHEN v_falta > 0 THEN v_entrega END,\n            CASE WHEN v_falta > 0 THEN v_tasa END,\n            COALESCE(NULLIF(v_fila->>''monto_equivalente_aporte'', '''')::numeric, (v_fila->>''monto'')::numeric),\n            NULLIF(v_fila->>''tasa_venta'', '''')::numeric\n        );');

        IF position('monto_equivalente_aporte' IN v_nueva) = 0 THEN
            RAISE EXCEPTION '13: no pude parchear fn_fdi_registrar_devolucion_general';
        END IF;
        EXECUTE v_nueva;
    END IF;

    -- 6d. Trigger fn_fdi_devolucion_guardar: comparar tope contra monto_equivalente_aporte
    v := pg_get_functiondef('public.fn_fdi_devolucion_guardar()'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('monto_equivalente_aporte' IN v) = 0 THEN
        v_nueva := replace(v,
            'SELECT COALESCE(sum(d.monto), 0) + NEW.monto',
            'SELECT COALESCE(sum(COALESCE(d.monto_equivalente_aporte, d.monto)), 0) + COALESCE(NEW.monto_equivalente_aporte, NEW.monto)');
        IF position('monto_equivalente_aporte' IN v_nueva) = 0 THEN
            RAISE EXCEPTION '13: no pude parchear fn_fdi_devolucion_guardar';
        END IF;
        EXECUTE v_nueva;
    END IF;
END;
$patch$;

COMMIT;
