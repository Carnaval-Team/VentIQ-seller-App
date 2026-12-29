-- ============================================================================
-- 14_capital_ajustes_y_costo_recepcion.sql
--
-- La liquidación general devolvía solo el costo de mercancía de cada línea:
--   1. fdi_v_aporte_linea repartía cada fuente por costo_linea / total_financiado,
--      así que los ajustes de compra financiados (origen_pago = 'fondo') quedaban
--      fuera de aporte_linea y nunca se devolvían.
--   2. fn_fdi_capital_general no devolvía los costos de recepción
--      (fdi_v_recepcion_costo_pendiente); solo lo hacía la vía por isotanque.
-- Medido en newa, liquidación 39: 200 u a 2.2357 USD de costo, devueltos 2.00.
--
-- Además el trigger de guardado buscaba aporte_linea también para las filas
-- `costo_recepcion` (sin aporte ni pago) y fallaba con «La fuente no financia».
--
-- Requiere 13_capital_en_moneda_venta.sql.
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF to_regprocedure('public._fdi_distribucion_monedas_venta(bigint[])') IS NULL
       OR to_regprocedure('public._fdi_tasa_a_cup(text,numeric)') IS NULL THEN
        RAISE EXCEPTION '14: falta 13_capital_en_moneda_venta.sql';
    END IF;
END;
$pre$;

-- 1. Cada línea recibe su costo + su parte de los ajustes financiados.
CREATE OR REPLACE VIEW public.fdi_v_aporte_linea AS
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
     WHERE a.estado = 'aportado'::text AND a.monto_eq_total > 0::numeric
    UNION ALL
    SELECT 'cuenta'::text AS text,
           p.id,
           NULL::bigint AS int8,
           p.id,
           p.id_compra,
           p.id_tienda,
           cu.id_inversor,
           p.moneda,
           p.tasa_a_total,
           p.monto_eq_total
      FROM public.fdi_dat_compra_pago p
      JOIN public.fdi_dat_cuenta cu ON cu.id = p.id_cuenta AND cu.id_tienda = p.id_tienda
     WHERE p.origen = 'fondo'::text AND p.monto_eq_total > 0::numeric
), totales AS (
    SELECT f.id_compra,
           sum(f.monto_eq_total) AS suma_fuentes
      FROM fuentes f
     GROUP BY f.id_compra
), lineas_base AS (
    SELECT l.id AS id_compra_linea,
           l.id_compra,
           l.id_tienda,
           l.id_producto,
           l.cantidad,
           l.costo_linea,
           NULLIF(btrim(l.isotanque), ''::text) AS isotanque,
           c.total_financiado,
           c.moneda_total,
           c.modo_liquidacion
      FROM public.fdi_dat_compra_linea l
      JOIN public.fdi_dat_compra c ON c.id = l.id_compra
     WHERE c.total_financiado > 0::numeric AND l.cantidad > 0::numeric AND l.costo_linea > 0::numeric
), ajustes AS (
    SELECT a.id_compra,
           COALESCE(sum(a.monto_capitalizado) FILTER (WHERE a.reparto = 'cantidad'), 0) AS aj_cantidad,
           COALESCE(sum(a.monto_capitalizado) FILTER (WHERE a.reparto <> 'cantidad'), 0) AS aj_valor
      FROM public.fdi_dat_compra_ajuste a
     WHERE a.origen_pago = 'fondo'
       AND a.monto_capitalizado > 0
     GROUP BY a.id_compra
), tot_lineas AS (
    SELECT lb.id_compra,
           sum(lb.cantidad) AS suma_cantidad,
           sum(lb.costo_linea) AS suma_costo
      FROM lineas_base lb
     GROUP BY lb.id_compra
), lineas AS (
    SELECT lb.*,
           lb.costo_linea
             + COALESCE(aj.aj_cantidad, 0) * lb.cantidad / NULLIF(tl.suma_cantidad, 0)
             + COALESCE(aj.aj_valor, 0) * lb.costo_linea / NULLIF(tl.suma_costo, 0) AS peso
      FROM lineas_base lb
      JOIN tot_lineas tl ON tl.id_compra = lb.id_compra
      LEFT JOIN ajustes aj ON aj.id_compra = lb.id_compra
), lineas_peso AS (
    SELECT l.*,
           sum(l.peso) OVER (PARTITION BY l.id_compra) AS suma_pesos
      FROM lineas l
), pares AS (
    SELECT f.via,
           f.id_fuente,
           f.id_aporte,
           f.id_pago,
           f.id_compra,
           f.id_tienda,
           f.id_inversor,
           f.moneda,
           f.tasa_a_total,
           f.monto_eq_total,
           l.id_compra_linea,
           l.id_producto,
           l.cantidad,
           l.costo_linea,
           l.isotanque,
           l.total_financiado,
           l.moneda_total,
           l.modo_liquidacion,
           t.suma_fuentes,
           l.peso,
           l.suma_pesos,
           round(f.monto_eq_total * l.peso / l.suma_pesos, 2) AS base
      FROM fuentes f
      JOIN lineas_peso l ON l.id_compra = f.id_compra AND l.id_tienda = f.id_tienda
      JOIN totales t ON t.id_compra = f.id_compra
), marcados AS (
    SELECT p.*,
           row_number() OVER (PARTITION BY p.id_compra_linea ORDER BY p.monto_eq_total DESC, p.via, p.id_fuente) AS rn,
           sum(p.base) OVER (PARTITION BY p.id_compra_linea) AS suma_bases,
           round(p.peso * p.suma_fuentes / p.suma_pesos, 2) AS objetivo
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
       CASE
           WHEN m.rn = 1 THEN round(m.objetivo - m.suma_bases, 2)
           ELSE 0::numeric
       END AS remanente_centavos,
       rep.reparto[m.rn] AS aporte_linea,
       rep.reparto[m.rn] / m.cantidad AS aporte_unidad
  FROM marcados m
  JOIN LATERAL (
      SELECT public.fn_fdi_aplicar_remanente((
                 SELECT array_agg(b.base ORDER BY b.rn)
                   FROM marcados b
                  WHERE b.id_compra_linea = m.id_compra_linea), m.objetivo, 1) AS reparto
  ) rep ON true;

-- 2. Liquidación general: también devuelve el capital de costos de recepción.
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
    v_rx          record;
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
                   o.recibida,
                   GREATEST(
                       0,
                       GREATEST(0, LEAST(o.cum_fin, o.previo + o.pedido) - (o.cum_fin - o.recibida))
                       - GREATEST(0, LEAST(o.cum_fin, o.previo) - (o.cum_fin - o.recibida))
                   ) AS qty
              FROM orden o
        )
        SELECT a.id_producto, a.id_compra_linea, a.cantidad_linea, a.recibida, a.qty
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

        IF v_bases IS NOT NULL THEN
            v_bases := public.fn_fdi_aplicar_remanente(v_bases, v_obj, 1);

            FOR i IN 1 .. cardinality(v_bases) LOOP
                v_monto := LEAST(GREATEST(COALESCE(v_bases[i], 0), 0), COALESCE(v_pend[i], 0));
                IF v_monto <= 0 THEN
                    CONTINUE;
                END IF;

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
                        'id_producto', v_ln.id_producto,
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
            END LOOP;
        END IF;

        -- Costos de recepción financiados por inversores, en proporción a lo vendido.
        FOR v_rx IN
            SELECT p.id_fuente,
                   p.id_inversor,
                   p.inversor,
                   COALESCE(c.moneda_total, p.moneda) AS moneda_ref,
                   p.pendiente
              FROM public.fdi_v_recepcion_costo_pendiente p
              LEFT JOIN public.fdi_dat_compra_linea cl ON cl.id = p.id_compra_linea
              LEFT JOIN public.fdi_dat_compra c ON c.id = cl.id_compra
             WHERE p.id_tienda = p_id_tienda
               AND p.id_compra_linea = v_ln.id_compra_linea
               AND p.pendiente > 0
             ORDER BY p.id_fuente
        LOOP
            IF COALESCE(v_ln.recibida, 0) <= 0 THEN
                CONTINUE;
            END IF;
            v_monto := LEAST(v_rx.pendiente, round(v_ln.qty / v_ln.recibida * v_rx.pendiente, 2));
            IF v_monto <= 0 THEN
                CONTINUE;
            END IF;

            SELECT array_agg(round(v_monto * v_pesos[k], 2) ORDER BY k)
              INTO v_partes
              FROM generate_subscripts(v_mon_v, 1) AS k;
            v_partes := public.fn_fdi_aplicar_remanente(v_partes, v_monto, 1);
            v_tasa_ap_cup := public._fdi_tasa_a_cup(v_rx.moneda_ref, v_tasa_usd);

            FOR j IN 1 .. cardinality(v_mon_v) LOOP
                v_eq_aporte := GREATEST(COALESCE(v_partes[j], 0), 0);
                IF v_eq_aporte <= 0 THEN
                    CONTINUE;
                END IF;
                IF upper(btrim(v_mon_v[j])) = upper(btrim(v_rx.moneda_ref)) THEN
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
                    'id_producto', v_ln.id_producto,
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
                    'moneda_aporte', v_rx.moneda_ref,
                    'monto_equivalente_aporte', v_eq_aporte,
                    'tasa_venta', round(COALESCE(v_tasa_conv, 1), 6),
                    'pendiente', v_rx.pendiente,
                    'tipo_origen', 'costo_recepcion'
                ));
            END LOOP;
        END LOOP;
    END LOOP;

    RETURN jsonb_build_object('filas', v_out, 'consumo', v_consumo);
END;
$function$;

-- 3. Registrar: guardar tipo_origen e id_recepcion_costo_fuente.
-- 4. Trigger: las filas de costo de recepción se topan contra su fuente.
DO $patch$
DECLARE
    v text;
    v_nueva text;
BEGIN
    v := pg_get_functiondef(
        'public.fn_fdi_registrar_devolucion_general(bigint,bigint,date,date,text,jsonb)'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('id_recepcion_costo_fuente' IN v) = 0 THEN
        v_nueva := replace(v,
            E'            monto_equivalente_aporte, tasa_venta\n        ) VALUES (',
            E'            monto_equivalente_aporte, tasa_venta,\n            tipo_origen, id_recepcion_costo_fuente\n        ) VALUES (');
        v_nueva := replace(v_nueva,
            E'            NULLIF(v_fila->>''tasa_venta'', '''')::numeric\n        );',
            E'            NULLIF(v_fila->>''tasa_venta'', '''')::numeric,\n            COALESCE(NULLIF(v_fila->>''tipo_origen'', ''''), ''venta''),\n            NULLIF(v_fila->>''id_recepcion_costo_fuente'', '''')::bigint\n        );');
        IF position('id_recepcion_costo_fuente' IN v_nueva) = 0 THEN
            RAISE EXCEPTION '14: no pude parchear fn_fdi_registrar_devolucion_general';
        END IF;
        EXECUTE v_nueva;
    END IF;

    v := pg_get_functiondef('public.fn_fdi_devolucion_guardar()'::regprocedure);
    v := replace(v, E'\r\n', E'\n');
    IF position('costo_recepcion' IN v) = 0 THEN
        v_nueva := replace(v,
            E'    SELECT p.aporte_linea\n      INTO v_tope',
            E'    IF NEW.tipo_origen = ''costo_recepcion'' THEN\n' ||
            E'        SELECT f.monto_eq_ref INTO v_fuente\n' ||
            E'          FROM public.fdi_dat_recepcion_costo_fuente f\n' ||
            E'         WHERE f.id = NEW.id_recepcion_costo_fuente;\n' ||
            E'        SELECT COALESCE(sum(COALESCE(d.monto_equivalente_aporte, d.monto)), 0)\n' ||
            E'               + COALESCE(NEW.monto_equivalente_aporte, NEW.monto)\n' ||
            E'          INTO v_suma\n' ||
            E'          FROM public.fdi_dat_inversor_devolucion d\n' ||
            E'         WHERE d.id_recepcion_costo_fuente = NEW.id_recepcion_costo_fuente;\n' ||
            E'        IF v_fuente IS NULL OR v_suma > v_fuente + 0.01 THEN\n' ||
            E'            RAISE EXCEPTION ''El capital devuelto (%) supera el costo de recepción (%)'',\n' ||
            E'                v_suma, v_fuente USING ERRCODE = ''22023'';\n' ||
            E'        END IF;\n' ||
            E'        RETURN NEW;\n' ||
            E'    END IF;\n\n' ||
            E'    SELECT p.aporte_linea\n      INTO v_tope');
        IF position('costo_recepcion' IN v_nueva) = 0 THEN
            RAISE EXCEPTION '14: no pude parchear fn_fdi_devolucion_guardar';
        END IF;
        EXECUTE v_nueva;
    END IF;
END;
$patch$;

COMMIT;
