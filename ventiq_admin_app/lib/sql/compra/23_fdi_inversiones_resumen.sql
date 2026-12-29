-- ============================================================================
-- 23_fdi_inversiones_resumen.sql
--
-- Lectura del capital que sigue invertido en el Fondo:
--   · compras: lo financiado de cada línea abierta que todavía no se recibió
--   · inventario: lo recibido que aún no se consumió, a costo_real de la
--     recepción (si la línea no tiene costo_real, al precio unitario)
--
-- El restante de inventario sigue el mismo FIFO que
-- `fn_fdi_participacion_producto`: ventas pagadas completadas, combustible por
-- isotanque. No mezcla monedas: las compras van en moneda_total y el
-- inventario en USD, que es la moneda de costo_real. Solo lectura.
-- SECURITY DEFINER con guarda de tienda. No crea tablas.
--
-- Requiere fdi_v_aporte_linea, las tablas de compra/recepción, costo_real y
-- el sub-libro de combustible.
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF to_regclass('public.fdi_v_aporte_linea') IS NULL
       OR to_regclass('public.fdi_dat_compra_recepcion_linea') IS NULL
       OR to_regclass('public.app_dat_recepcion_productos') IS NULL
       OR to_regclass('public.fdi_dat_combustible_movimiento') IS NULL
       OR to_regprocedure('public.fn_combustible_asignacion_fifo(bigint,bigint,date,date)') IS NULL THEN
        RAISE EXCEPTION '23: faltan fdi_v_aporte_linea, recepción, costo_real o combustible';
    END IF;
    IF NOT EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'app_dat_recepcion_productos'
           AND column_name = 'costo_real'
    ) THEN
        RAISE EXCEPTION '23: falta app_dat_recepcion_productos.costo_real';
    END IF;
END;
$pre$;

CREATE OR REPLACE FUNCTION public.fn_fdi_inversiones_resumen(p_id_tienda bigint)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_resultado jsonb;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_access_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    WITH recibido_panel AS (
        -- Misma cuenta que el panel de pendientes: toda recepción ligada,
        -- también la cancelada, para que el pendiente coincida.
        SELECT rl.id_compra_linea,
               COALESCE(sum(rl.cantidad_recibida), 0) AS recibido
          FROM public.fdi_dat_compra_recepcion_linea rl
         WHERE rl.id_tienda = p_id_tienda
         GROUP BY rl.id_compra_linea
    ),
    costo_rx AS (
        SELECT rl.id_compra_linea,
               CASE
                   WHEN sum(rl.cantidad_recibida) > 0 THEN
                       sum(
                           rl.cantidad_recibida
                           * COALESCE(NULLIF(rp.costo_real, 0), rp.precio_unitario, 0)
                       ) / sum(rl.cantidad_recibida)
                   ELSE 0
               END AS costo_real
          FROM public.fdi_dat_compra_recepcion_linea rl
          JOIN public.fdi_dat_compra_recepcion r ON r.id = rl.id_compra_recepcion
          JOIN public.app_dat_recepcion_productos rp
            ON rp.id = rl.id_recepcion_producto
          LEFT JOIN LATERAL (
              SELECT eo.estado
                FROM public.app_dat_estado_operacion eo
               WHERE eo.id_operacion = r.id_operacion
               ORDER BY eo.id DESC
               LIMIT 1
          ) e ON true
         WHERE rl.id_tienda = p_id_tienda
           AND rl.id_recepcion_producto IS NOT NULL
           AND COALESCE(e.estado, 0) = 2
         GROUP BY rl.id_compra_linea
    ),
    vendido AS (
        SELECT ep.id_producto,
               COALESCE(sum(ep.cantidad), 0) AS cantidad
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
          JOIN public.app_dat_extraccion_productos ep ON ep.id_operacion = o.id
          JOIN public.app_dat_producto pr
            ON pr.id = ep.id_producto AND pr.id_tienda = p_id_tienda
         WHERE o.id_tienda = p_id_tienda
           AND e.estado = 2
           AND COALESCE(pr.es_combustible, false) = false
         GROUP BY ep.id_producto
    ),
    lineas AS (
        SELECT l.id AS id_compra_linea,
               l.id_compra,
               l.id_producto,
               l.cantidad,
               COALESCE(rec.recibido, 0) AS recibido_panel,
               GREATEST(0, l.cantidad - COALESCE(rec.recibido, 0)) AS pendiente_qty,
               c.numero_compra,
               c.estado,
               c.moneda_total,
               p.denominacion AS producto,
               COALESCE(p.es_combustible, false) AS combustible,
               COALESCE(pr.denominacion, '') AS proveedor
          FROM public.fdi_dat_compra_linea l
          JOIN public.fdi_dat_compra c ON c.id = l.id_compra
          JOIN public.app_dat_producto p ON p.id = l.id_producto
          LEFT JOIN public.app_dat_proveedor pr ON pr.id = c.id_proveedor
          LEFT JOIN recibido_panel rec ON rec.id_compra_linea = l.id
         WHERE l.id_tienda = p_id_tienda
           AND c.estado NOT IN ('cancelada', 'anulada')
           AND l.cantidad > 0
    ),
    recibidas AS (
        SELECT l.id AS id_compra_linea,
               l.id_producto,
               NULL::text AS isotanque,
               sum(rl.cantidad_recibida) AS recibida,
               min(r.created_at) AS fecha,
               COALESCE(v.cantidad, 0) AS consumo_pool,
               0::numeric AS inicial
          FROM public.fdi_dat_compra_linea l
          JOIN public.app_dat_producto p
            ON p.id = l.id_producto AND COALESCE(p.es_combustible, false) = false
          JOIN public.fdi_dat_compra_recepcion_linea rl ON rl.id_compra_linea = l.id
          JOIN public.fdi_dat_compra_recepcion r ON r.id = rl.id_compra_recepcion
          LEFT JOIN LATERAL (
              SELECT eo.estado
                FROM public.app_dat_estado_operacion eo
               WHERE eo.id_operacion = r.id_operacion
               ORDER BY eo.id DESC
               LIMIT 1
          ) e ON true
          LEFT JOIN vendido v ON v.id_producto = l.id_producto
         WHERE l.id_tienda = p_id_tienda
           AND COALESCE(e.estado, 0) NOT IN (3, 4)
         GROUP BY l.id, l.id_producto, v.cantidad
        HAVING sum(rl.cantidad_recibida) > 0
    ),
    tanques AS (
        SELECT m.id_producto,
               public.fn_combustible_normalizar(m.isotanque) AS isotanque,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'inicial'), 0) AS inicial,
               COALESCE(sum(m.cantidad) FILTER (WHERE m.tipo = 'merma'), 0) AS merma
          FROM public.fdi_dat_combustible_movimiento m
         WHERE m.id_tienda = p_id_tienda
           AND public.fn_combustible_normalizar(m.isotanque) IS NOT NULL
           AND public.fn_combustible_normalizar(m.isotanque) <> 'SIN ASIGNAR'
         GROUP BY m.id_producto, 2
    ),
    vendido_tanque AS (
        SELECT p.id AS id_producto,
               f.isotanque,
               COALESCE(sum(f.cantidad), 0) AS vendido
          FROM public.app_dat_producto p
          CROSS JOIN LATERAL public.fn_combustible_asignacion_fifo(
                   p_id_tienda, p.id, NULL, CURRENT_DATE) f
         WHERE p.id_tienda = p_id_tienda
           AND COALESCE(p.es_combustible, false) = true
         GROUP BY p.id, f.isotanque
    ),
    lineas_fuel AS (
        SELECT l.id AS id_compra_linea,
               l.id_producto,
               public.fn_combustible_normalizar(l.isotanque) AS isotanque,
               COALESCE(sum(m.cantidad) FILTER (
                   WHERE m.tipo = 'recepcion'
                     AND COALESCE(e.estado, 0) NOT IN (3, 4)
               ), 0) AS recibida,
               min(m.created_at) FILTER (WHERE m.tipo = 'recepcion') AS fecha,
               COALESCE(vt.vendido, 0) + COALESCE(tq.merma, 0) AS consumo_pool,
               COALESCE(tq.inicial, 0) AS inicial
          FROM public.fdi_dat_compra_linea l
          JOIN public.app_dat_producto p
            ON p.id = l.id_producto AND COALESCE(p.es_combustible, false) = true
          JOIN public.fdi_dat_combustible_movimiento m ON m.id_compra_linea = l.id
          LEFT JOIN LATERAL (
              SELECT eo.estado
                FROM public.app_dat_estado_operacion eo
               WHERE eo.id_operacion = m.id_operacion
               ORDER BY eo.id DESC
               LIMIT 1
          ) e ON true
          LEFT JOIN vendido_tanque vt
            ON vt.id_producto = l.id_producto
           AND vt.isotanque = public.fn_combustible_normalizar(l.isotanque)
          LEFT JOIN tanques tq
            ON tq.id_producto = l.id_producto
           AND tq.isotanque = public.fn_combustible_normalizar(l.isotanque)
         WHERE l.id_tienda = p_id_tienda
           AND public.fn_combustible_normalizar(l.isotanque) IS NOT NULL
           AND public.fn_combustible_normalizar(l.isotanque) <> 'SIN ASIGNAR'
         GROUP BY l.id, l.id_producto, l.isotanque, vt.vendido, tq.merma, tq.inicial
        HAVING COALESCE(sum(m.cantidad) FILTER (
                   WHERE m.tipo = 'recepcion'
                     AND COALESCE(e.estado, 0) NOT IN (3, 4)
               ), 0) > 0
    ),
    pool AS (
        SELECT * FROM recibidas
        UNION ALL
        SELECT * FROM lineas_fuel
    ),
    orden AS (
        SELECT p.*,
               sum(p.recibida) OVER (
                   PARTITION BY p.id_producto, p.isotanque
                   ORDER BY p.fecha, p.id_compra_linea
                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
               ) AS cum_fin
          FROM pool p
    ),
    vivo AS (
        SELECT o.id_compra_linea,
               o.recibida,
               GREATEST(
                   0,
                   o.recibida - GREATEST(
                       0,
                       LEAST(o.cum_fin, GREATEST(o.consumo_pool - o.inicial, 0))
                       - (o.cum_fin - o.recibida)
                   )
               ) AS restante
          FROM orden o
    ),
    recibido_vivo AS (
        SELECT rl.id_compra_linea,
               COALESCE(sum(rl.cantidad_recibida), 0) AS recibido
          FROM public.fdi_dat_compra_recepcion_linea rl
          JOIN public.fdi_dat_compra_recepcion r ON r.id = rl.id_compra_recepcion
          LEFT JOIN LATERAL (
              SELECT eo.estado
                FROM public.app_dat_estado_operacion eo
               WHERE eo.id_operacion = r.id_operacion
               ORDER BY eo.id DESC
               LIMIT 1
          ) e ON true
         WHERE rl.id_tienda = p_id_tienda
           AND COALESCE(e.estado, 0) NOT IN (3, 4)
         GROUP BY rl.id_compra_linea
    ),
    compras_inv AS (
        SELECT al.id_inversor,
               COALESCE(i.nombre, 'Sin inversor') AS inversor,
               ln.moneda_total AS moneda,
               ln.id_compra,
               ln.numero_compra,
               ln.proveedor,
               ln.id_producto,
               ln.producto,
               ln.pendiente_qty,
               round(ln.pendiente_qty / ln.cantidad * al.aporte_linea, 2) AS monto
          FROM lineas ln
          JOIN public.fdi_v_aporte_linea al
            ON al.id_compra_linea = ln.id_compra_linea
           AND al.id_tienda = p_id_tienda
          LEFT JOIN public.fdi_dat_inversor i
            ON i.id = al.id_inversor AND i.id_tienda = p_id_tienda
         WHERE ln.estado IN ('creada', 'reservada', 'pagada', 'entrega_parcial')
           AND ln.pendiente_qty > 0
           AND al.aporte_linea > 0
    ),
    inventario_inv AS (
        SELECT al.id_inversor,
               COALESCE(i.nombre, 'Sin inversor') AS inversor,
               'USD'::text AS moneda,
               ln.id_compra,
               ln.numero_compra,
               ln.id_producto,
               ln.producto,
               CASE
                   WHEN ln.combustible AND v.recibida > 0 THEN
                       v.restante / v.recibida * COALESCE(rv.recibido, 0)
                   ELSE v.restante
               END AS restante,
               round(cx.costo_real, 4) AS costo_real,
               round(
                   CASE
                       WHEN ln.cantidad = 0 OR al.costo_linea = 0 THEN 0
                       ELSE (
                           CASE
                               WHEN ln.combustible AND v.recibida > 0 THEN
                                   v.restante / v.recibida * COALESCE(rv.recibido, 0)
                               ELSE v.restante
                           END
                       ) * cx.costo_real * al.aporte_linea / al.costo_linea
                   END,
                   2
               ) AS monto
          FROM vivo v
          JOIN lineas ln ON ln.id_compra_linea = v.id_compra_linea
          LEFT JOIN recibido_vivo rv ON rv.id_compra_linea = v.id_compra_linea
          JOIN costo_rx cx ON cx.id_compra_linea = v.id_compra_linea
          JOIN public.fdi_v_aporte_linea al
            ON al.id_compra_linea = v.id_compra_linea
           AND al.id_tienda = p_id_tienda
          LEFT JOIN public.fdi_dat_inversor i
            ON i.id = al.id_inversor AND i.id_tienda = p_id_tienda
         WHERE v.restante > 0
           AND cx.costo_real > 0
           AND al.aporte_linea > 0
    ),
    por_inversor AS (
        SELECT COALESCE(c.id_inversor, n.id_inversor) AS id_inversor,
               COALESCE(c.inversor, n.inversor) AS inversor,
               COALESCE(c.moneda, n.moneda) AS moneda,
               COALESCE(c.compras, 0) AS compras,
               COALESCE(n.inventario, 0) AS inventario
          FROM (
              SELECT id_inversor, inversor, moneda, sum(monto) AS compras
                FROM compras_inv
               GROUP BY id_inversor, inversor, moneda
          ) c
          FULL JOIN (
              SELECT id_inversor, inversor, moneda, sum(monto) AS inventario
                FROM inventario_inv
               GROUP BY id_inversor, inversor, moneda
          ) n
            ON n.id_inversor IS NOT DISTINCT FROM c.id_inversor
           AND n.moneda = c.moneda
    )
    SELECT jsonb_build_object(
        'id_tienda', p_id_tienda,
        'totales', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'moneda', t.moneda,
                       'compras', t.compras,
                       'inventario', t.inventario,
                       'total', t.compras + t.inventario
                   ) ORDER BY t.moneda)
              FROM (
                  SELECT moneda,
                         round(sum(compras), 2) AS compras,
                         round(sum(inventario), 2) AS inventario
                    FROM por_inversor
                   GROUP BY moneda
              ) t
        ), '[]'::jsonb),
        'inversores', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id_inversor', p.id_inversor,
                       'nombre', p.inversor,
                       'moneda', p.moneda,
                       'compras', round(p.compras, 2),
                       'inventario', round(p.inventario, 2),
                       'total', round(p.compras + p.inventario, 2)
                   ) ORDER BY p.inversor, p.moneda)
              FROM por_inversor p
             WHERE p.compras + p.inventario > 0
        ), '[]'::jsonb),
        'compras', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id_inversor', c.id_inversor,
                       'inversor', c.inversor,
                       'id_compra', c.id_compra,
                       'numero_compra', c.numero_compra,
                       'proveedor', c.proveedor,
                       'producto', c.producto,
                       'cantidad_pendiente', round(c.pendiente_qty, 4),
                       'moneda', c.moneda,
                       'monto', c.monto
                   ) ORDER BY c.numero_compra, c.producto, c.inversor)
              FROM compras_inv c
             WHERE c.monto > 0
        ), '[]'::jsonb),
        'inventario', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                       'id_inversor', n.id_inversor,
                       'inversor', n.inversor,
                       'id_compra', n.id_compra,
                       'numero_compra', n.numero_compra,
                       'producto', n.producto,
                       'cantidad', round(n.restante, 4),
                       'costo_real', n.costo_real,
                       'moneda', n.moneda,
                       'monto', n.monto
                   ) ORDER BY n.producto, n.numero_compra, n.inversor)
              FROM inventario_inv n
             WHERE n.monto > 0
        ), '[]'::jsonb)
    )
      INTO v_resultado;

    RETURN v_resultado;
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_inversiones_resumen(bigint) IS
    'Capital invertido: compras abiertas aún no recibidas más inventario restante a costo_real de la recepción, por inversor y moneda.';

REVOKE ALL ON FUNCTION public.fn_fdi_inversiones_resumen(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_inversiones_resumen(bigint) TO authenticated;

COMMIT;
