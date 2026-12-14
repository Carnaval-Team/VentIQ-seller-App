-- ============================================================================
-- 02_funciones.sql — Combustibles (fase 2): resumen, FIFO y detalle
--
-- Plan: docs/planes/combustibles/PLAN.md · Fase 2 · «Reglas de cálculo».
-- REQUIERE: 01_esquema.sql aplicado.
--
--   fn_combustible_resumen           · JSON por producto/isotanque + descuadre
--   fn_combustible_asignacion_fifo   · STABLE, solo lectura, determinista
--   fn_combustible_detalle           · movimientos + ventas asignadas
--
-- Reglas (una sola definición, la comparten card y liquidación):
--   Recibido  = Σ movimientos tipo 'recepcion' cuya operación NO tenga último
--               estado 3 (cancelada) ni 4 (devuelta). Las filas no se borran.
--   Mermado   = Σ tipo 'merma'.
--   Inicial   = Σ tipo 'inicial'.
--   Vendido   = asignación FIFO de las ventas reales (no se escribe aquí).
--   Existencia teórica = inicial + recibido − mermado − vendido.
--   Existencia real    = última fila del ledger de stock por producto/ubicación
--                        en los almacenes de la tienda (criterio id = MAX(id),
--                        igual que funcionalidad_servicentro/05_stock_en_config).
--   Descuadre          = real − Σ teórica (nunca se corrige solo).
--   Valor              = existencia teórica × precio_promedio de la presentación base.
--
-- Periodo: las cifras de movimiento/venta del periodo se filtran por fecha; la
-- existencia teórica, el stock real y el descuadre son ACUMULADOS (son stock,
-- no flujo). Se devuelven ambos: `recibido`/`vendido`/... del periodo y
-- `*_total` acumulados.
--
-- FIFO: las ventas se asignan sobre TODO el histórico hasta `p_hasta` y luego se
-- devuelven solo las del periodo. Así una venta antigua consume el tanque viejo
-- aunque el periodo empiece después. Determinista: (created_at, id) para ventas
-- y (primera recepción, id) para tanques.
--
-- ROLLBACK: 02_funciones_rollback.sql
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 1) Asignación FIFO (STABLE, sin escrituras)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_combustible_asignacion_fifo(
    p_id_tienda   bigint,
    p_id_producto bigint,
    p_desde       date DEFAULT NULL,
    p_hasta       date DEFAULT NULL
)
RETURNS TABLE (
    id_operacion_venta bigint,
    id_producto        bigint,
    isotanque          text,
    cantidad           numeric
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_id_tipo_venta bigint;
    v_desde         timestamptz := p_desde::timestamptz;
    v_hasta         timestamptz := (p_hasta + 1)::timestamptz;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.app_dat_producto pr
                    WHERE pr.id = p_id_producto AND pr.id_tienda = p_id_tienda) THEN
        RAISE EXCEPTION 'Producto % no encontrado en la tienda %', p_id_producto, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    SELECT t.id INTO v_id_tipo_venta
      FROM public.app_nom_tipo_operacion t
     WHERE lower(t.denominacion) = 'venta'
     LIMIT 1;
    IF v_id_tipo_venta IS NULL THEN
        RETURN;
    END IF;

    RETURN QUERY
    WITH mov AS (
        SELECT m.id AS mov_id,
               m.isotanque,
               m.tipo,
               m.created_at,
               CASE WHEN m.tipo = 'inicial'   THEN  m.cantidad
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
         WHERE m.id_tienda = p_id_tienda
           AND m.id_producto = p_id_producto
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
    tanque_ord AS (
        SELECT s.isotanque,
               s.saldo,
               COALESCE(sum(s.saldo) OVER (
                   ORDER BY COALESCE(s.primera_recepcion, 'infinity'::timestamptz), s.primer_id
                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW), 0) AS cum_fin
          FROM saldo s
    ),
    total AS (
        SELECT COALESCE(sum(t.saldo), 0) AS total_saldo FROM tanque_ord t
    ),
    ventas AS (
        SELECT o.id AS id_op,
               o.created_at,
               ex.cantidad
          FROM public.app_dat_operaciones o
          JOIN public.app_dat_operacion_venta ov
            ON ov.id_operacion = o.id AND ov.es_pagada = true
          JOIN LATERAL (
                SELECT eo.estado
                  FROM public.app_dat_estado_operacion eo
                 WHERE eo.id_operacion = o.id
                 ORDER BY eo.id DESC
                 LIMIT 1
          ) e ON true
          JOIN (
                SELECT ep.id_operacion, sum(ep.cantidad) AS cantidad
                  FROM public.app_dat_extraccion_productos ep
                 WHERE ep.id_producto = p_id_producto
                 GROUP BY ep.id_operacion
          ) ex ON ex.id_operacion = o.id
         WHERE o.id_tienda = p_id_tienda
           AND o.id_tipo_operacion = v_id_tipo_venta
           AND e.estado = 2
           AND (v_hasta IS NULL OR o.created_at < v_hasta)
    ),
    ventas_ord AS (
        SELECT v.id_op,
               v.cantidad,
               (v_desde IS NULL OR v.created_at >= v_desde) AS en_rango,
               sum(v.cantidad) OVER (
                   ORDER BY v.created_at, v.id_op
                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_fin
          FROM ventas v
    )
    SELECT x.id_op,
           p_id_producto,
           x.isotanque,
           x.cantidad
      FROM (
            SELECT vo.id_op,
                   t.isotanque,
                   vo.en_rango,
                   round(GREATEST(0::numeric,
                                  LEAST(t.cum_fin, vo.cum_fin)
                                  - GREATEST(t.cum_fin - t.saldo, vo.cum_fin - vo.cantidad)), 4) AS cantidad
              FROM ventas_ord vo
              CROSS JOIN tanque_ord t
            UNION ALL
            SELECT vo.id_op,
                   'SIN ASIGNAR'::text,
                   vo.en_rango,
                   round(
                       GREATEST(0::numeric, GREATEST(0::numeric, vo.cum_fin - tot.total_saldo)
                                            - GREATEST(0::numeric, vo.cum_fin - vo.cantidad - tot.total_saldo)
                       ), 4) AS cantidad
              FROM ventas_ord vo
              CROSS JOIN total tot
      ) x
     WHERE x.cantidad > 0
       AND x.en_rango
     ORDER BY x.id_op, x.isotanque;
END;
$function$;

COMMENT ON FUNCTION public.fn_combustible_asignacion_fifo(bigint,bigint,date,date)
    IS 'Asigna FIFO las ventas reales de un producto contra los saldos de sus isotanques (orden: primera recepción, id). STABLE y sin escrituras. El remanente va a SIN ASIGNAR.';

-- ---------------------------------------------------------------------------
-- 2) Resumen por producto e isotanque
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_combustible_resumen(
    p_id_tienda bigint,
    p_desde     date DEFAULT NULL,
    p_hasta     date DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_desde timestamptz := p_desde::timestamptz;
    v_hasta timestamptz := (p_hasta + 1)::timestamptz;
    v_prod  jsonb;
    v_tot   jsonb;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    WITH prod AS (
        SELECT p.id            AS id_producto,
               p.denominacion  AS producto,
               p.sku,
               p.um,
               COALESCE((
                   SELECT round(pp.precio_promedio::numeric, 6)
                     FROM public.app_dat_producto_presentacion pp
                    WHERE pp.id_producto = p.id AND pp.es_base = true
                    ORDER BY pp.id
                    LIMIT 1), 0) AS precio_promedio
          FROM public.app_dat_producto p
         WHERE p.id_tienda = p_id_tienda
           AND COALESCE(p.es_combustible, false) = true
           AND p.deleted_at IS NULL
    ),
    mov AS (
        SELECT m.id_producto,
               m.isotanque,
               m.tipo,
               m.id,
               m.created_at,
               m.cantidad,
               CASE WHEN m.tipo = 'recepcion' OR m.tipo = 'merma'
                    THEN NOT (COALESCE(e.ultimo_estado, 0) IN (3, 4))
                    ELSE true END AS vigente,
               (v_desde IS NULL OR m.created_at >= v_desde)
               AND (v_hasta IS NULL OR m.created_at < v_hasta) AS en_periodo
          FROM public.fdi_dat_combustible_movimiento m
          LEFT JOIN LATERAL (
                SELECT eo.estado AS ultimo_estado
                  FROM public.app_dat_estado_operacion eo
                 WHERE eo.id_operacion = m.id_operacion
                 ORDER BY eo.id DESC
                 LIMIT 1
          ) e ON true
         WHERE m.id_tienda = p_id_tienda
    ),
    fifo_total AS (
        SELECT f.id_producto, f.isotanque, sum(f.cantidad) AS cantidad
          FROM prod p
          CROSS JOIN LATERAL public.fn_combustible_asignacion_fifo(p_id_tienda, p.id_producto, NULL, NULL) f
         GROUP BY f.id_producto, f.isotanque
    ),
    fifo_periodo AS (
        SELECT f.id_producto, f.isotanque, sum(f.cantidad) AS cantidad
          FROM prod p
          CROSS JOIN LATERAL public.fn_combustible_asignacion_fifo(p_id_tienda, p.id_producto, p_desde, p_hasta) f
         GROUP BY f.id_producto, f.isotanque
    ),
    tanques AS (
        SELECT mv.id_producto, mv.isotanque
          FROM mov mv
         WHERE mv.isotanque <> 'SIN ASIGNAR'
        UNION
        SELECT ft.id_producto, ft.isotanque
          FROM fifo_total ft
         WHERE ft.isotanque <> 'SIN ASIGNAR'
    ),
    base AS (
        SELECT t.id_producto,
               t.isotanque,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'inicial'   AND m.vigente), 0) AS inicial_total,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'recepcion' AND m.vigente), 0) AS recibido_total,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'merma'     AND m.vigente), 0) AS mermado_total,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'inicial'   AND m.vigente AND m.en_periodo), 0) AS inicial,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'recepcion' AND m.vigente AND m.en_periodo), 0) AS recibido,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'merma'     AND m.vigente AND m.en_periodo), 0) AS mermado,
               min(m.created_at) FILTER (WHERE m.tipo = 'recepcion') AS primera_recepcion,
               min(m.id) AS primer_id,
               COALESCE(ft.cantidad, 0) AS vendido_total,
               COALESCE(fp.cantidad, 0) AS vendido
          FROM tanques t
          LEFT JOIN mov m
            ON m.id_producto = t.id_producto AND m.isotanque = t.isotanque
          LEFT JOIN fifo_total ft
            ON ft.id_producto = t.id_producto AND ft.isotanque = t.isotanque
          LEFT JOIN fifo_periodo fp
            ON fp.id_producto = t.id_producto AND fp.isotanque = t.isotanque
         GROUP BY t.id_producto, t.isotanque, ft.cantidad, fp.cantidad
    ),
    iso AS (
        SELECT b.id_producto,
               b.isotanque,
               b.primera_recepcion,
               b.primer_id,
               b.inicial, b.recibido, b.mermado, b.vendido,
               b.inicial_total, b.recibido_total, b.mermado_total, b.vendido_total,
               b.inicial_total + b.recibido_total - b.mermado_total - b.vendido_total AS existencia_teorica
          FROM base b
    ),
    iso_json AS (
        SELECT i.id_producto,
               jsonb_agg(jsonb_build_object(
                   'isotanque',          i.isotanque,
                   'inicial',            i.inicial,
                   'recibido',           i.recibido,
                   'mermado',            i.mermado,
                   'vendido',            i.vendido,
                   'inicial_total',      i.inicial_total,
                   'recibido_total',     i.recibido_total,
                   'mermado_total',      i.mermado_total,
                   'vendido_total',      i.vendido_total,
                   'existencia_teorica', i.existencia_teorica,
                   'primera_recepcion',  i.primera_recepcion,
                   'primer_id',          i.primer_id,
                   'valor',              round(i.existencia_teorica * p.precio_promedio, 2)
               ) ORDER BY COALESCE(i.primera_recepcion, 'infinity'::timestamptz), COALESCE(i.primer_id, 9223372036854775807), i.isotanque) AS isotanques,
               COALESCE(sum(i.existencia_teorica), 0) AS existencia_teorica,
               COALESCE(sum(round(i.existencia_teorica * p.precio_promedio, 2)), 0) AS valor,
               COALESCE(sum(i.recibido), 0) AS recibido,
               COALESCE(sum(i.mermado), 0)  AS mermado,
               COALESCE(sum(i.vendido), 0)  AS vendido,
               COALESCE(sum(i.recibido_total), 0) AS recibido_total,
               COALESCE(sum(i.mermado_total), 0)  AS mermado_total,
               COALESCE(sum(i.vendido_total), 0)  AS vendido_total
          FROM iso i
          JOIN prod p ON p.id_producto = i.id_producto
         GROUP BY i.id_producto, p.precio_promedio
    ),
    stock AS (
        SELECT ip.id_producto, COALESCE(sum(ip.cantidad_final), 0) AS stock_real
          FROM public.app_dat_inventario_productos ip
          JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
          JOIN public.app_dat_almacen al ON al.id = la.id_almacen
         WHERE al.id_tienda = p_id_tienda
           AND al.deleted_at IS NULL
           AND ip.id = (
               SELECT max(ip2.id)
                 FROM public.app_dat_inventario_productos ip2
                WHERE ip2.id_producto = ip.id_producto
                  AND COALESCE(ip2.id_variante, 0) = COALESCE(ip.id_variante, 0)
                  AND COALESCE(ip2.id_opcion_variante, 0) = COALESCE(ip.id_opcion_variante, 0)
                  AND COALESCE(ip2.id_presentacion, 0) = COALESCE(ip.id_presentacion, 0)
                  AND COALESCE(ip2.id_ubicacion, 0) = COALESCE(ip.id_ubicacion, 0)
           )
         GROUP BY ip.id_producto
    ),
    sin_asignar AS (
        -- Periodo y acumulado salen de fuentes distintas: sumarlos juntos
        -- contaría dos veces el remanente cuando el periodo es nulo.
        SELECT p.id_producto,
               COALESCE((SELECT sum(fp.cantidad) FROM fifo_periodo fp
                          WHERE fp.id_producto = p.id_producto AND fp.isotanque = 'SIN ASIGNAR'), 0) AS cantidad,
               COALESCE((SELECT sum(ft.cantidad) FROM fifo_total ft
                          WHERE ft.id_producto = p.id_producto AND ft.isotanque = 'SIN ASIGNAR'), 0) AS cantidad_total
          FROM prod p
    ),
    filas AS (
        SELECT p.id_producto,
               p.producto,
               p.sku,
               p.um,
               p.precio_promedio,
               COALESCE(st.stock_real, 0) AS stock_real,
               COALESCE(ij.existencia_teorica, 0) AS existencia_teorica,
               COALESCE(st.stock_real, 0) - COALESCE(ij.existencia_teorica, 0) AS descuadre,
               COALESCE(ij.valor, 0) AS valor,
               COALESCE(ij.recibido, 0) AS recibido,
               COALESCE(ij.mermado, 0)  AS mermado,
               COALESCE(ij.vendido, 0)  AS vendido,
               COALESCE(ij.recibido_total, 0) AS recibido_total,
               COALESCE(ij.mermado_total, 0)  AS mermado_total,
               COALESCE(ij.vendido_total, 0)  AS vendido_total,
               COALESCE(sa.cantidad, 0)       AS sin_asignar,
               COALESCE(sa.cantidad_total, 0) AS sin_asignar_total,
               COALESCE(ij.isotanques, '[]'::jsonb) AS isotanques
          FROM prod p
          LEFT JOIN iso_json ij ON ij.id_producto = p.id_producto
          LEFT JOIN stock st ON st.id_producto = p.id_producto
          LEFT JOIN sin_asignar sa ON sa.id_producto = p.id_producto
    )
    SELECT COALESCE(jsonb_agg(to_jsonb(f) ORDER BY f.producto, f.id_producto), '[]'::jsonb),
           jsonb_build_object(
               'recibido',        COALESCE(sum(f.recibido), 0),
               'mermado',         COALESCE(sum(f.mermado), 0),
               'vendido',         COALESCE(sum(f.vendido), 0),
               'valor',           COALESCE(sum(f.valor), 0),
               'descuadre',       COALESCE(sum(f.descuadre), 0),
               'sin_asignar',     COALESCE(sum(f.sin_asignar), 0),
               'recibido_total',  COALESCE(sum(f.recibido_total), 0),
               'mermado_total',   COALESCE(sum(f.mermado_total), 0),
               'vendido_total',   COALESCE(sum(f.vendido_total), 0),
               'sin_asignar_total', COALESCE(sum(f.sin_asignar_total), 0)
           )
      INTO v_prod, v_tot
      FROM filas f;

    RETURN jsonb_build_object(
        'id_tienda', p_id_tienda,
        'desde',     p_desde,
        'hasta',     p_hasta,
        'productos', COALESCE(v_prod, '[]'::jsonb),
        'totales',   v_tot
    );
END;
$function$;

COMMENT ON FUNCTION public.fn_combustible_resumen(bigint,date,date)
    IS 'Resumen de combustibles: por producto y por isotanque (inicial/recibido/mermado/vendido del periodo, acumulados, existencia teórica, valor), stock real, descuadre y SIN ASIGNAR.';

-- ---------------------------------------------------------------------------
-- 3) Detalle del isotanque
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_combustible_detalle(
    p_id_tienda   bigint,
    p_id_producto bigint,
    p_isotanque   text,
    p_desde       date DEFAULT NULL,
    p_hasta       date DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_iso   text := public.fn_combustible_normalizar(p_isotanque);
    v_prod  record;
    v_desde timestamptz := p_desde::timestamptz;
    v_hasta timestamptz := (p_hasta + 1)::timestamptz;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    SELECT p.id, p.denominacion, p.sku, p.um
      INTO v_prod
      FROM public.app_dat_producto p
     WHERE p.id = p_id_producto AND p.id_tienda = p_id_tienda;
    IF v_prod.id IS NULL THEN
        RAISE EXCEPTION 'Producto % no encontrado en la tienda %', p_id_producto, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    IF v_iso IS NULL THEN
        RAISE EXCEPTION 'Indique el isotanque a consultar' USING ERRCODE = '22023';
    END IF;

    RETURN (
        SELECT jsonb_build_object(
                   'id_tienda',   p_id_tienda,
                   'id_producto', v_prod.id,
                   'producto',    v_prod.denominacion,
                   'sku',         v_prod.sku,
                   'um',          v_prod.um,
                   'isotanque',   v_iso,
                   'desde',       p_desde,
                   'hasta',       p_hasta,
                   'movimientos', COALESCE(jsonb_agg(to_jsonb(r)
                                        ORDER BY r.fecha DESC, r.orden DESC), '[]'::jsonb))
          FROM (
                -- Sub-libro del tanque. Las recepciones canceladas NO se ocultan:
                -- se marcan `cancelada` para que el descuadre tenga explicación.
                SELECT m.created_at AS fecha,
                       m.id         AS orden,
                       m.tipo,
                       m.cantidad,
                       m.id_operacion,
                       m.id_compra_linea,
                       m.nota,
                       m.created_by,
                       (SELECT NULLIF(btrim(COALESCE(t.nombres, '') || ' ' || COALESCE(t.apellidos, '')), '')
                          FROM public.app_dat_trabajadores t
                         WHERE t.uuid = m.created_by
                         LIMIT 1) AS autor,
                       CASE WHEN m.tipo = 'recepcion' OR m.tipo = 'merma'
                            THEN COALESCE(e.ultimo_estado, 0) IN (3, 4)
                            ELSE false END AS cancelada
                  FROM public.fdi_dat_combustible_movimiento m
                  LEFT JOIN LATERAL (
                        SELECT eo.estado AS ultimo_estado
                          FROM public.app_dat_estado_operacion eo
                         WHERE eo.id_operacion = m.id_operacion
                         ORDER BY eo.id DESC
                         LIMIT 1
                  ) e ON true
                 WHERE m.id_tienda = p_id_tienda
                   AND m.id_producto = p_id_producto
                   AND m.isotanque = v_iso
                   AND (v_desde IS NULL OR m.created_at >= v_desde)
                   AND (v_hasta IS NULL OR m.created_at < v_hasta)
                UNION ALL
                -- Ventas asignadas FIFO a este tanque (o al comodín SIN ASIGNAR).
                -- Se leen del mismo motor que el resumen: nunca se contradicen.
                SELECT o.created_at AS fecha,
                       f.id_operacion_venta AS orden,
                       'venta'::text AS tipo,
                       f.cantidad,
                       f.id_operacion_venta AS id_operacion,
                       NULL::bigint AS id_compra_linea,
                       NULL::text AS nota,
                       NULL::uuid AS created_by,
                       NULL::text AS autor,
                       false AS cancelada
                  FROM public.fn_combustible_asignacion_fifo(p_id_tienda, p_id_producto, NULL, NULL) f
                  LEFT JOIN public.app_dat_operaciones o ON o.id = f.id_operacion_venta
                 WHERE f.isotanque = v_iso
                   AND (v_desde IS NULL OR o.created_at >= v_desde)
                   AND (v_hasta IS NULL OR o.created_at < v_hasta)
          ) r
    );
END;
$function$;

COMMENT ON FUNCTION public.fn_combustible_detalle(bigint,bigint,text,date,date)
    IS 'Detalle de un isotanque: iniciales, recepciones (con marca cancelada), mermas y ventas asignadas FIFO, por fecha descendente.';

REVOKE ALL ON FUNCTION public.fn_combustible_asignacion_fifo(bigint,bigint,date,date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_combustible_resumen(bigint,date,date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_combustible_detalle(bigint,bigint,text,date,date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_combustible_asignacion_fifo(bigint,bigint,date,date) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_combustible_resumen(bigint,date,date) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_combustible_detalle(bigint,bigint,text,date,date) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4) Verificación interna (no escribe)
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v integer;
BEGIN
    SELECT count(*) INTO v FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('fn_combustible_resumen','fn_combustible_asignacion_fifo','fn_combustible_detalle');
    IF v <> 3 THEN RAISE EXCEPTION 'Faltan funciones de combustible: % de 3', v; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public' AND p.proname = 'fn_combustible_asignacion_fifo'
           AND p.provolatile = 's'
    ) THEN
        RAISE EXCEPTION 'fn_combustible_asignacion_fifo debe ser STABLE';
    END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;