-- ============================================================================
-- fn_reporte_ventas_por_turno: rendimiento (timeout en fn_reporte_ventas_por_turno_v2)
-- ============================================================================
-- Cuerpo base: el desplegado en main el 2026-11-30 (incluye el criterio de
-- fix_reporte_ventas_por_turno_sin_cierre.sql). Firma y resultado sin cambios.
--
-- Causa: los CTE productos_por_operacion y pagos_por_operacion agregaban TODA
-- app_dat_extraccion_productos (~261k filas) y app_dat_pago_venta (~139k) con
-- GROUP BY antes de unirlas a las ventas del turno.
-- Cambio único: esos agregados pasan a LEFT JOIN LATERAL por id_operacion sobre
-- las ventas ya filtradas (usa idx_extraccion_operacion e
-- idx_pago_venta_operacion_venta). La selección de ventas (DISTINCT ON por
-- operación) se mantiene igual.
--
-- Medido en main, tienda 174, 2026-11-01..2026-11-18 (19 turnos, 2635 ventas):
--   antes 10.3 s · después ~0.15 s · resultado idéntico (EXCEPT en ambos sentidos = 0).
-- fn_reporte_ventas_por_turno_v2 la envuelve y no requiere cambios
-- (fn_desglose_monedas_turno ≈ 25 ms por turno).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_reporte_ventas_por_turno(
  p_uuid_usuario uuid DEFAULT NULL::uuid,
  p_fecha_desde date DEFAULT NULL::date,
  p_fecha_hasta date DEFAULT NULL::date,
  p_id_tienda bigint DEFAULT NULL::bigint
)
RETURNS TABLE(
  id_turno bigint,
  id_tpv bigint,
  tpv_nombre character varying,
  estado_turno smallint,
  fecha_apertura timestamp with time zone,
  fecha_cierre timestamp with time zone,
  uuid_usuario uuid,
  nombres character varying,
  apellidos character varying,
  nombre_completo character varying,
  total_ventas bigint,
  total_productos_vendidos numeric,
  total_dinero_efectivo numeric,
  total_dinero_transferencia numeric,
  total_dinero_general numeric,
  total_importe_ventas numeric,
  productos_diferentes_vendidos bigint,
  primera_venta timestamp with time zone,
  ultima_venta timestamp with time zone
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_fecha_inicio timestamptz;
  v_fecha_fin timestamptz;
  v_id_tipo_venta bigint;
BEGIN
  v_fecha_inicio := COALESCE(p_fecha_desde, CURRENT_DATE)::timestamptz;
  v_fecha_fin := (COALESCE(p_fecha_hasta, CURRENT_DATE) + INTERVAL '1 day')::timestamptz;

  SELECT tipo.id
    INTO v_id_tipo_venta
    FROM public.app_nom_tipo_operacion tipo
   WHERE LOWER(tipo.denominacion) = 'venta'
   ORDER BY tipo.id
   LIMIT 1;

  IF v_id_tipo_venta IS NULL THEN
    RETURN;
  END IF;

  RETURN QUERY
  WITH turnos AS (
    SELECT
      ct.id AS turno_id,
      ct.id_tpv AS turno_tpv_id,
      tp.denominacion AS turno_tpv_nombre,
      ct.estado::smallint AS turno_estado,
      ct.fecha_apertura AS turno_apertura,
      ct.fecha_cierre AS turno_cierre,
      ct.id_operacion_apertura AS op_apertura,
      ct.id_operacion_cierre AS op_cierre,
      COALESCE(ct.fecha_cierre, now()) AS turno_fin,
      -- Primera operación del siguiente turno del mismo vendedor y TPV: tope para
      -- turnos sin operación de cierre (evita contar ventas de turnos posteriores).
      (SELECT MIN(n.id_operacion_apertura)
         FROM public.app_dat_caja_turno n
        WHERE n.id_tpv = ct.id_tpv
          AND n.id_vendedor = ct.id_vendedor
          AND n.id_operacion_apertura > ct.id_operacion_apertura
      ) AS op_siguiente_apertura,
      vendedor.uuid AS vendedor_uuid,
      trabajador.nombres AS vendedor_nombres,
      trabajador.apellidos AS vendedor_apellidos,
      CONCAT_WS(' ', trabajador.nombres, trabajador.apellidos)::varchar
        AS vendedor_nombre_completo
    FROM public.app_dat_caja_turno ct
    INNER JOIN public.app_dat_tpv tp
      ON tp.id = ct.id_tpv
    INNER JOIN public.app_dat_vendedor vendedor
      ON vendedor.id = ct.id_vendedor
    INNER JOIN public.app_dat_trabajadores trabajador
      ON trabajador.id = vendedor.id_trabajador
    WHERE ct.fecha_apertura >= v_fecha_inicio
      AND ct.fecha_apertura < v_fecha_fin
      AND (p_id_tienda IS NULL OR tp.id_tienda = p_id_tienda)
      AND (p_uuid_usuario IS NULL OR vendedor.uuid = p_uuid_usuario)
  ),
  ventas_turno AS (
    SELECT DISTINCT ON (o.id)
      t.turno_id,
      o.id AS id_operacion,
      o.created_at
    FROM turnos t
    INNER JOIN public.app_dat_operaciones o
      ON o.uuid = t.vendedor_uuid
     AND o.id_tipo_operacion = v_id_tipo_venta
     AND o.id >= t.op_apertura
     -- Con operación de cierre: rango por id (criterio de main, sin cambios).
     -- Sin operación de cierre (turnos viejos o aún abiertos): rango por fecha
     -- hasta fecha_cierre / now(), acotado por el siguiente turno. Antes se usaba
     -- MAX(id) global y se contaban todas las ventas posteriores del vendedor.
     AND CASE
           WHEN t.op_cierre IS NOT NULL THEN o.id <= t.op_cierre
           ELSE o.created_at <= t.turno_fin
                AND (t.op_siguiente_apertura IS NULL OR o.id < t.op_siguiente_apertura)
         END
    INNER JOIN public.app_dat_operacion_venta ov
      ON ov.id_operacion = o.id
     AND ov.id_tpv = t.turno_tpv_id
     AND ov.es_pagada = true
    INNER JOIN LATERAL (
      SELECT eo.estado
      FROM public.app_dat_estado_operacion eo
      WHERE eo.id_operacion = o.id
      ORDER BY eo.id DESC
      LIMIT 1
    ) est ON est.estado = 2
    WHERE (p_id_tienda IS NULL OR o.id_tienda = p_id_tienda)
    ORDER BY o.id, t.turno_id
  ),
  ventas AS (
    SELECT
      vt.turno_id,
      vt.id_operacion,
      vt.created_at,
      COALESCE(ppo.total_productos, 0) AS total_productos,
      COALESCE(ppo.total_importe, 0) AS total_importe,
      COALESCE(ppo.productos_diferentes, 0) AS productos_diferentes,
      COALESCE(pago.total_efectivo, 0) AS total_efectivo,
      COALESCE(pago.total_transferencia, 0) AS total_transferencia,
      COALESCE(pago.total_general, 0) AS total_general
    FROM ventas_turno vt
    LEFT JOIN LATERAL (
      SELECT
        SUM(ep.cantidad) AS total_productos,
        SUM(ep.importe) AS total_importe,
        COUNT(DISTINCT ep.id_producto) AS productos_diferentes
      FROM public.app_dat_extraccion_productos ep
      WHERE ep.id_operacion = vt.id_operacion
    ) ppo ON true
    LEFT JOIN LATERAL (
      SELECT
        SUM(CASE WHEN pv.id_medio_pago = 1 THEN pv.monto ELSE 0 END) AS total_efectivo,
        SUM(CASE WHEN pv.id_medio_pago <> 1 THEN pv.monto ELSE 0 END) AS total_transferencia,
        SUM(pv.monto) AS total_general
      FROM public.app_dat_pago_venta pv
      WHERE pv.id_operacion_venta = vt.id_operacion
    ) pago ON true
  )
  SELECT
    t.turno_id,
    t.turno_tpv_id,
    t.turno_tpv_nombre,
    t.turno_estado,
    t.turno_apertura,
    t.turno_cierre,
    t.vendedor_uuid,
    t.vendedor_nombres,
    t.vendedor_apellidos,
    t.vendedor_nombre_completo,
    COUNT(v.id_operacion)::bigint,
    COALESCE(SUM(v.total_productos), 0)::numeric,
    COALESCE(SUM(v.total_efectivo), 0)::numeric,
    COALESCE(SUM(v.total_transferencia), 0)::numeric,
    COALESCE(SUM(v.total_general), 0)::numeric,
    COALESCE(SUM(v.total_importe), 0)::numeric,
    COALESCE(SUM(v.productos_diferentes), 0)::bigint,
    MIN(v.created_at),
    MAX(v.created_at)
  FROM turnos t
  LEFT JOIN ventas v ON v.turno_id = t.turno_id
  GROUP BY
    t.turno_id,
    t.turno_tpv_id,
    t.turno_tpv_nombre,
    t.turno_estado,
    t.turno_apertura,
    t.turno_cierre,
    t.vendedor_uuid,
    t.vendedor_nombres,
    t.vendedor_apellidos,
    t.vendedor_nombre_completo
  ORDER BY t.turno_apertura DESC, t.turno_tpv_id, t.turno_id;
END;
$function$;

-- ============================================================================
-- fn_reporte_ventas_por_turno_vendedor: mismo problema y mismo arreglo
-- ============================================================================
-- Cuerpo base: el desplegado en main el 2026-11-30. Firma, criterio de turnos
-- (reporte_tpvs_modo_turno) y resultado sin cambios; solo los agregados de
-- productos y pagos pasan a LEFT JOIN LATERAL sobre las ventas ya filtradas.
-- Comparado en main (tienda 174, modo 'solapado', 2026-11-01..2026-11-18):
-- 3 vendedores, 2635 ventas, total 3.651.670, EXCEPT en ambos sentidos = 0;
-- la versión nueva tarda ~0.2 s.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_reporte_ventas_por_turno_vendedor(
  p_uuid_usuario uuid DEFAULT NULL::uuid,
  p_fecha_desde date DEFAULT NULL::date,
  p_fecha_hasta date DEFAULT NULL::date,
  p_id_tienda bigint DEFAULT NULL::bigint
)
RETURNS TABLE(
  uuid_usuario uuid,
  nombres character varying,
  apellidos character varying,
  nombre_completo character varying,
  total_ventas bigint,
  total_productos_vendidos numeric,
  total_dinero_efectivo numeric,
  total_dinero_transferencia numeric,
  total_dinero_general numeric,
  total_importe_ventas numeric,
  productos_diferentes_vendidos bigint,
  primera_venta timestamp with time zone,
  ultima_venta timestamp with time zone
)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_fecha_inicio timestamptz;
    v_fecha_fin    timestamptz;
    v_id_tipo_venta bigint;
    v_modo_turno   text := 'solapado';
BEGIN
    v_fecha_inicio := COALESCE(p_fecha_desde, CURRENT_DATE)::timestamptz;
    v_fecha_fin    := (COALESCE(p_fecha_hasta, CURRENT_DATE) + INTERVAL '1 day')::timestamptz;

    -- Obtener el tipo de operación "venta".
    SELECT tipo.id
      INTO v_id_tipo_venta
      FROM public.app_nom_tipo_operacion tipo
     WHERE LOWER(tipo.denominacion) = 'venta'
     ORDER BY tipo.id
     LIMIT 1;

    IF v_id_tipo_venta IS NULL THEN
        RETURN;
    END IF;

    -- Criterio de turnos configurado en la tienda (default 'solapado').
    IF p_id_tienda IS NOT NULL THEN
        SELECT cfg.reporte_tpvs_modo_turno
          INTO v_modo_turno
          FROM public.app_dat_configuracion_tienda cfg
         WHERE cfg.id_tienda = p_id_tienda
         LIMIT 1;
        v_modo_turno := COALESCE(v_modo_turno, 'solapado');
    END IF;

    RETURN QUERY
    WITH turnos AS (
        -- 'apertura_en_periodo': solo turnos abiertos dentro del rango.
        -- 'solapado': cualquier turno que toque la ventana (abierto antes y
        -- aún abierto, o cerrado dentro/después de ella).
        SELECT
            ct.id                       AS turno_id,
            ct.id_tpv                   AS turno_tpv_id,
            ct.id_operacion_apertura    AS op_apertura,
            ct.id_operacion_cierre      AS op_cierre,
            ct.estado                   AS turno_estado,
            vendedor.uuid               AS vendedor_uuid,
            trabajador.nombres          AS vendedor_nombres,
            trabajador.apellidos        AS vendedor_apellidos,
            CONCAT_WS(' ', trabajador.nombres, trabajador.apellidos)::varchar
                                        AS vendedor_nombre_completo
        FROM public.app_dat_caja_turno ct
        INNER JOIN public.app_dat_tpv tp
            ON tp.id = ct.id_tpv
        INNER JOIN public.app_dat_vendedor vendedor
            ON vendedor.id = ct.id_vendedor
        INNER JOIN public.app_dat_trabajadores trabajador
            ON trabajador.id = vendedor.id_trabajador
        WHERE (
                (v_modo_turno = 'apertura_en_periodo'
                    AND ct.fecha_apertura >= v_fecha_inicio)
                OR
                (v_modo_turno <> 'apertura_en_periodo'
                    AND COALESCE(ct.fecha_cierre, NOW()) >= v_fecha_inicio)
              )
          AND ct.fecha_apertura < v_fecha_fin
          AND (p_id_tienda IS NULL OR tp.id_tienda = p_id_tienda)
          AND (p_uuid_usuario IS NULL OR vendedor.uuid = p_uuid_usuario)
    ),
    rangos_vendedor AS (
        SELECT
            t.vendedor_uuid,
            t.vendedor_nombres,
            t.vendedor_apellidos,
            t.vendedor_nombre_completo,
            t.turno_tpv_id,
            t.op_apertura,
            COALESCE(t.op_cierre, (SELECT MAX(o2.id) FROM public.app_dat_operaciones o2))
                AS op_cierre_efectivo
        FROM turnos t
    ),
    ventas_turno AS (
        -- Las operaciones se delimitan por id_operacion (apertura..cierre).
        -- En modo 'solapado' además se recortan por created_at a la ventana
        -- pedida; en 'apertura_en_periodo' el turno se cuenta completo hasta
        -- su cierre.
        SELECT DISTINCT ON (o.id)
            rv.vendedor_uuid,
            rv.vendedor_nombres,
            rv.vendedor_apellidos,
            rv.vendedor_nombre_completo,
            o.id            AS id_operacion,
            o.created_at
        FROM rangos_vendedor rv
        INNER JOIN public.app_dat_operaciones o
            ON o.uuid = rv.vendedor_uuid
           AND o.id_tipo_operacion = v_id_tipo_venta
           AND o.id >= rv.op_apertura
           AND o.id <= rv.op_cierre_efectivo
           AND (
                 v_modo_turno = 'apertura_en_periodo'
                 OR (o.created_at >= v_fecha_inicio AND o.created_at < v_fecha_fin)
               )
        INNER JOIN public.app_dat_operacion_venta ov
            ON ov.id_operacion = o.id
           AND ov.id_tpv = rv.turno_tpv_id
           AND ov.es_pagada = true
        INNER JOIN LATERAL (
            SELECT eo.estado
            FROM public.app_dat_estado_operacion eo
            WHERE eo.id_operacion = o.id
            ORDER BY eo.id DESC
            LIMIT 1
        ) est ON est.estado = 2
        WHERE (p_id_tienda IS NULL OR o.id_tienda = p_id_tienda)
        ORDER BY o.id
    ),
    ventas AS (
        SELECT
            vt.vendedor_uuid,
            vt.vendedor_nombres,
            vt.vendedor_apellidos,
            vt.vendedor_nombre_completo,
            vt.id_operacion,
            vt.created_at,
            COALESCE(ppo.total_productos, 0)     AS total_productos,
            COALESCE(ppo.total_importe, 0)        AS total_importe,
            COALESCE(ppo.productos_diferentes, 0) AS productos_diferentes,
            COALESCE(pago.total_efectivo, 0)      AS total_efectivo,
            COALESCE(pago.total_transferencia, 0) AS total_transferencia,
            COALESCE(pago.total_general, 0)       AS total_general
        FROM ventas_turno vt
        LEFT JOIN LATERAL (
            SELECT
                SUM(ep.cantidad)              AS total_productos,
                SUM(ep.importe)               AS total_importe,
                COUNT(DISTINCT ep.id_producto) AS productos_diferentes
            FROM public.app_dat_extraccion_productos ep
            WHERE ep.id_operacion = vt.id_operacion
        ) ppo ON true
        LEFT JOIN LATERAL (
            SELECT
                SUM(CASE WHEN pv.id_medio_pago = 1 THEN pv.monto ELSE 0 END) AS total_efectivo,
                SUM(CASE WHEN pv.id_medio_pago <> 1 THEN pv.monto ELSE 0 END) AS total_transferencia,
                SUM(pv.monto) AS total_general
            FROM public.app_dat_pago_venta pv
            WHERE pv.id_operacion_venta = vt.id_operacion
        ) pago ON true
    )
    SELECT
        v.vendedor_uuid,
        v.vendedor_nombres,
        v.vendedor_apellidos,
        v.vendedor_nombre_completo,
        COUNT(v.id_operacion)::bigint                       AS total_ventas,
        COALESCE(SUM(v.total_productos), 0)::numeric        AS total_productos_vendidos,
        COALESCE(SUM(v.total_efectivo), 0)::numeric         AS total_dinero_efectivo,
        COALESCE(SUM(v.total_transferencia), 0)::numeric    AS total_dinero_transferencia,
        COALESCE(SUM(v.total_general), 0)::numeric          AS total_dinero_general,
        COALESCE(SUM(v.total_importe), 0)::numeric          AS total_importe_ventas,
        COALESCE(SUM(v.productos_diferentes), 0)::bigint    AS productos_diferentes_vendidos,
        MIN(v.created_at)                                    AS primera_venta,
        MAX(v.created_at)                                    AS ultima_venta
    FROM ventas v
    GROUP BY
        v.vendedor_uuid,
        v.vendedor_nombres,
        v.vendedor_apellidos,
        v.vendedor_nombre_completo
    ORDER BY total_dinero_general DESC, total_ventas DESC;
END;
$function$;
