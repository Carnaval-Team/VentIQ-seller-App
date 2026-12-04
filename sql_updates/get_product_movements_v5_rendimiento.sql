-- get_product_movements_v5: el kardex de la tienda 196 (producto 7973,
-- 2026-12-01 .. 2026-12-03, limit 500) muere por statement_timeout.
--
-- La firma y las columnas no cambian. CREATE OR REPLACE conserva los GRANT.
--
-- Causas:
--   1. Un bucle inicial recorre TODO el historial del producto (sin fechas)
--      solo para emitir RAISE NOTICE.
--   2. created_at::date impide usar un índice por rango. Cada llamada lee
--      el historial completo del producto.
--   3. El log de la orden, el estado y fn_presentacion_item_json se calculan
--      para todas las filas del rango y después se aplica LIMIT.
--   4. El turno de caja se busca con OR en cada movimiento, no solo en
--      apertura (16) y cierre (17).
--
-- Ejecutar en este orden. No envolver el paso 1 en BEGIN/COMMIT:
-- CREATE INDEX CONCURRENTLY no puede ir dentro de una transacción.
-- Si un índice queda INVALID, borrarlo con DROP INDEX CONCURRENTLY
-- y volver a lanzar esa sentencia sola.

-- ── Paso 1. Índices (cada sentencia por separado) ──────────────────────────
CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_inventario_producto_created_at
    ON public.app_dat_inventario_productos (id_producto, created_at DESC);

CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_ajuste_producto_ubicacion_created
    ON public.app_dat_ajuste_inventario (id_producto, id_ubicacion, created_at);

ANALYZE public.app_dat_inventario_productos;
ANALYZE public.app_dat_ajuste_inventario;

-- ── Paso 2. Función (puede ir en una transacción) ──────────────────────────
-- Medido: postgres ~44 ms / 8 filas; SET ROLE authenticated sin JWT ~8748 ms /
-- 0 filas y el curl de la API sigue en 57014. El join a app_dat_operaciones
-- aplica fn_config_tienda_puede_leer por fila bajo RLS y se come los 8 s.
-- Misma solución que get_productos_completos_by_tienda_*: SECURITY DEFINER
-- + check_user_has_access_to_tienda sobre la tienda del producto. Los índices
-- del paso 1 y el rango timestamptz se mantienen.
-- Si el paso 1 ya se ejecutó, correr solo desde este BEGIN.
BEGIN;

CREATE OR REPLACE FUNCTION public.get_product_movements_v5(p_id_producto bigint, p_fecha_desde date DEFAULT NULL::date, p_fecha_hasta date DEFAULT NULL::date, p_tipo_operacion_id bigint DEFAULT NULL::bigint, p_id_almacen bigint DEFAULT NULL::bigint, p_offset integer DEFAULT 0, p_limit integer DEFAULT 20)
 RETURNS TABLE(id bigint, id_operacion bigint, tipo_movimiento character varying, tipo_operacion_id bigint, tipo_operacion character varying, cantidad numeric, precio_unitario numeric, costo_real numeric, importe_real numeric, fecha timestamp with time zone, usuario_uuid uuid, ubicacion_id bigint, ubicacion_nombre character varying, almacen_id bigint, almacen_nombre character varying, proveedor_id bigint, proveedor_nombre character varying, observaciones character varying, entregado_por character varying, recibido_por character varying, autorizado_por character varying, motivo character varying, observaciones_extraccion character varying, comentario_completado character varying, cantidad_inicial numeric, cantidad_final numeric, estado_operacion smallint, estado_operacion_nombre character varying, total_count bigint, id_presentacion bigint, presentacion_nombre character varying, presentacion_factor numeric, cantidad_formateada text, id_conversion bigint, es_conversion boolean, movimiento_etiqueta text, motivo_modificacion text, cantidad_orden numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_catalog'
AS $function$
DECLARE
  v_id_tienda bigint;
  v_es_servicio boolean;
  v_es_elaborado boolean;
  v_desde timestamptz;
  v_hasta timestamptz;
BEGIN
  SELECT p.id_tienda,
         COALESCE(p.es_servicio, false),
         COALESCE(p.es_elaborado, false)
    INTO v_id_tienda, v_es_servicio, v_es_elaborado
  FROM public.app_dat_producto p
  WHERE p.id = p_id_producto;

  IF v_id_tienda IS NULL THEN
    RAISE EXCEPTION 'Producto % no encontrado', p_id_producto;
  END IF;

  PERFORM public.check_user_has_access_to_tienda(v_id_tienda);

  -- Misma zona que created_at::date; límites fuera del SQL del RETURN QUERY.
  v_desde := COALESCE(
    p_fecha_desde::timestamp AT TIME ZONE current_setting('TimeZone'),
    '-infinity'::timestamptz
  );
  v_hasta := COALESCE(
    (p_fecha_hasta + 1)::timestamp AT TIME ZONE current_setting('TimeZone'),
    'infinity'::timestamptz
  );

  RETURN QUERY
  WITH producto_info AS (
    SELECT v_es_servicio AS es_servicio,
           v_es_elaborado AS es_elaborado
  ),
  -- Movimientos normales: partir de inventario y resolver detalle
  movimientos_inventario AS (
    SELECT
      inv.id                  AS inv_id,
      inv.id_producto,
      inv.cantidad_inicial,
      inv.cantidad_final,
      inv.id_proveedor        AS inv_id_proveedor,
      inv.id_ubicacion        AS inv_id_ubicacion,
      inv.created_at          AS inv_created_at,
      COALESCE(inv.id_presentacion, rp.id_presentacion, ep.id_presentacion, cp.id_presentacion) AS mov_id_presentacion,
      inv.id_conversion       AS mov_id_conversion,

      -- Tipo de movimiento
      CASE
        WHEN inv.id_recepcion  IS NOT NULL THEN 'Recepción'::VARCHAR
        WHEN inv.id_extraccion IS NOT NULL THEN 'Extracción'::VARCHAR
        WHEN inv.id_control    IS NOT NULL THEN 'Control'::VARCHAR
        WHEN inv.id_conversion IS NOT NULL THEN 'Conversión'::VARCHAR
        ELSE 'Reajuste'::VARCHAR
      END                     AS tipo_movimiento,

      -- IDs de detalle
      inv.id_recepcion,
      inv.id_extraccion,
      inv.id_control,

      -- Campos de recepción
      rp.id                   AS rp_id,
      rp.id_operacion         AS rp_id_operacion,
      rp.cantidad             AS rp_cantidad,
      rp.precio_unitario      AS rp_precio_unitario,
      rp.costo_real           AS rp_costo_real,
      rp.id_ubicacion         AS rp_id_ubicacion,
      rp.id_proveedor         AS rp_id_proveedor,
      rp.created_at           AS rp_created_at,

      -- Campos de extracción
      ep.id                   AS ep_id,
      ep.id_operacion         AS ep_id_operacion,
      CASE WHEN inv.id_extraccion IS NOT NULL THEN COALESCE(abs(inv.cantidad_final - inv.cantidad_inicial), ep.cantidad) ELSE ep.cantidad END AS ep_cantidad,
      ep.precio_unitario      AS ep_precio_unitario,
      ep.importe_real         AS ep_importe_real,
      ep.id_ubicacion         AS ep_id_ubicacion,
      CASE WHEN ep.id IS NOT NULL THEN inv.created_at ELSE ep.created_at END AS ep_created_at,

      -- Campos de control
      cp.id                   AS cp_id,
      cp.id_operacion         AS cp_id_operacion,
      cp.cantidad             AS cp_cantidad,
      cp.id_ubicacion         AS cp_id_ubicacion,
      cp.created_at           AS cp_created_at

    FROM app_dat_inventario_productos inv
    LEFT JOIN app_dat_recepcion_productos  rp ON rp.id = inv.id_recepcion
    LEFT JOIN app_dat_extraccion_productos ep ON ep.id = inv.id_extraccion
    LEFT JOIN app_dat_control_productos    cp ON cp.id = inv.id_control
    WHERE inv.id_producto = p_id_producto
      AND inv.created_at >= v_desde
      AND inv.created_at < v_hasta
      -- Garantía: un registro inv nunca debe tener más de una FK activa
      -- Si por error de datos tuviera dos, tomamos solo la primera encontrada
      AND (
        (inv.id_recepcion IS NOT NULL AND inv.id_extraccion IS NULL AND inv.id_control IS NULL)
        OR (inv.id_extraccion IS NOT NULL AND inv.id_recepcion IS NULL AND inv.id_control IS NULL)
        OR (inv.id_control IS NOT NULL AND inv.id_recepcion IS NULL AND inv.id_extraccion IS NULL)
        OR (inv.id_recepcion IS NULL AND inv.id_extraccion IS NULL AND inv.id_control IS NULL)
      )
  ),
  -- Extracciones directas para productos de servicio o elaborado
  -- (no generan movimiento en app_dat_inventario_productos)
  extracciones_servicio_elaborado AS (
    SELECT
      ep.id                   AS inv_id,
      ep.id_producto,
      NULL::NUMERIC           AS cantidad_inicial,
      NULL::NUMERIC           AS cantidad_final,
      NULL::BIGINT            AS inv_id_proveedor,
      ep.id_ubicacion         AS inv_id_ubicacion,
      ep.created_at           AS inv_created_at,
      ep.id_presentacion      AS mov_id_presentacion,
      NULL::BIGINT            AS mov_id_conversion,
      'Extracción'::VARCHAR   AS tipo_movimiento,
      NULL::BIGINT            AS id_recepcion,
      ep.id                   AS id_extraccion,
      NULL::BIGINT            AS id_control,
      NULL::BIGINT            AS rp_id,
      NULL::BIGINT            AS rp_id_operacion,
      NULL::NUMERIC           AS rp_cantidad,
      NULL::NUMERIC           AS rp_precio_unitario,
      NULL::NUMERIC           AS rp_costo_real,
      NULL::BIGINT            AS rp_id_ubicacion,
      NULL::BIGINT            AS rp_id_proveedor,
      NULL::TIMESTAMP WITH TIME ZONE AS rp_created_at,
      ep.id                   AS ep_id,
      ep.id_operacion         AS ep_id_operacion,
      ep.cantidad             AS ep_cantidad,
      ep.precio_unitario      AS ep_precio_unitario,
      ep.importe_real         AS ep_importe_real,
      ep.id_ubicacion         AS ep_id_ubicacion,
      ep.created_at           AS ep_created_at,
      NULL::BIGINT            AS cp_id,
      NULL::BIGINT            AS cp_id_operacion,
      NULL::NUMERIC           AS cp_cantidad,
      NULL::BIGINT            AS cp_id_ubicacion,
      NULL::TIMESTAMP WITH TIME ZONE AS cp_created_at
    FROM app_dat_extraccion_productos ep
    CROSS JOIN producto_info pi
    WHERE ep.id_producto = p_id_producto
      AND (pi.es_servicio = true OR pi.es_elaborado = true)
      AND ep.created_at >= v_desde
      AND ep.created_at < v_hasta
  ),
  -- Apertura (16) / Cierre (17) de caja: viven solo en control_productos,
  -- NUNCA generan filas en app_dat_inventario_productos.
  controles_apertura_cierre AS (
    SELECT
      cp.id                   AS inv_id,
      cp.id_producto,
      NULL::NUMERIC           AS cantidad_inicial,
      cp.cantidad             AS cantidad_final, -- stock contado en el control
      NULL::BIGINT            AS inv_id_proveedor,
      cp.id_ubicacion         AS inv_id_ubicacion,
      COALESCE(cp.created_at, o.created_at) AS inv_created_at,
      cp.id_presentacion      AS mov_id_presentacion,
      NULL::BIGINT            AS mov_id_conversion,
      'Control'::VARCHAR      AS tipo_movimiento,
      NULL::BIGINT            AS id_recepcion,
      NULL::BIGINT            AS id_extraccion,
      cp.id                   AS id_control,
      NULL::BIGINT            AS rp_id,
      NULL::BIGINT            AS rp_id_operacion,
      NULL::NUMERIC           AS rp_cantidad,
      NULL::NUMERIC           AS rp_precio_unitario,
      NULL::NUMERIC           AS rp_costo_real,
      NULL::BIGINT            AS rp_id_ubicacion,
      NULL::BIGINT            AS rp_id_proveedor,
      NULL::TIMESTAMP WITH TIME ZONE AS rp_created_at,
      NULL::BIGINT            AS ep_id,
      NULL::BIGINT            AS ep_id_operacion,
      NULL::NUMERIC           AS ep_cantidad,
      NULL::NUMERIC           AS ep_precio_unitario,
      NULL::NUMERIC           AS ep_importe_real,
      NULL::BIGINT            AS ep_id_ubicacion,
      NULL::TIMESTAMP WITH TIME ZONE AS ep_created_at,
      cp.id                   AS cp_id,
      cp.id_operacion         AS cp_id_operacion,
      cp.cantidad             AS cp_cantidad,
      cp.id_ubicacion         AS cp_id_ubicacion,
      COALESCE(cp.created_at, o.created_at) AS cp_created_at
    FROM app_dat_control_productos cp
    INNER JOIN app_dat_operaciones o ON o.id = cp.id_operacion
    WHERE cp.id_producto = p_id_producto
      AND o.id_tipo_operacion IN (16, 17)
      AND NOT EXISTS (
        SELECT 1
        FROM app_dat_inventario_productos inv
        WHERE inv.id_control = cp.id
      )
      AND COALESCE(cp.created_at, o.created_at) >= v_desde
      AND COALESCE(cp.created_at, o.created_at) < v_hasta
  ),
  -- Base unificada: inventario + servicios/elaborados + apertura/cierre
  base AS (
    SELECT * FROM movimientos_inventario
    UNION ALL
    SELECT * FROM extracciones_servicio_elaborado
    UNION ALL
    SELECT * FROM controles_apertura_cierre
  ),
  con_operacion AS (
    -- Resolver la operación padre directamente desde el detalle (solo registros con FK)
    SELECT
      b.*,
      COALESCE(b.rp_id_operacion, b.ep_id_operacion, b.cp_id_operacion) AS id_op
    FROM base b
    WHERE COALESCE(b.rp_id_operacion, b.ep_id_operacion, b.cp_id_operacion) IS NOT NULL
  ),
  -- Separar en dos: ajustes (con registro en app_dat_ajuste_inventario) y cancelaciones
  reajustes_reales AS (
    SELECT
      b.inv_id, b.id_producto, b.cantidad_inicial, b.cantidad_final,
      b.inv_id_proveedor, b.inv_created_at, b.mov_id_presentacion, b.mov_id_conversion,
      b.tipo_movimiento,
      b.id_recepcion, b.id_extraccion, b.id_control,
      b.rp_id, b.ep_id, b.cp_id,
      b.rp_cantidad, b.ep_cantidad, b.cp_cantidad,
      b.rp_precio_unitario, b.ep_precio_unitario,
      b.rp_costo_real, b.ep_importe_real,
      b.rp_created_at, b.ep_created_at, b.cp_created_at,
      b.rp_id_operacion, b.ep_id_operacion, b.cp_id_operacion,
      -- Intentar encontrar ajuste por id_producto + created_at (misma transacción)
      aj.id_operacion        AS aj_id_operacion,
      aj.id                  AS aj_id,
      op_aj.observaciones    AS aj_observaciones,
      nto_aj.denominacion    AS aj_tipo_op_nombre,
      op_aj.id_tipo_operacion  AS aj_id_tipo_operacion,
      aj.id_ubicacion          AS aj_id_ubicacion,
      aj_la.denominacion       AS aj_la_nombre,
      aj_la.id_almacen         AS aj_la_id_almacen,
      aj_alm.denominacion      AS aj_alm_nombre,
      est_aj.comentario        AS aj_comentario_completado,
      -- ubicación del registro inventario (para cancelaciones)
      b.inv_id_ubicacion       AS canc_id_ubicacion,
      inv_la.denominacion      AS canc_la_nombre,
      inv_la.id_almacen        AS canc_la_id_almacen,
      inv_alm.denominacion     AS canc_alm_nombre
    FROM base b
    LEFT JOIN LATERAL (
      SELECT aj2.id, aj2.id_operacion, aj2.id_ubicacion
      FROM app_dat_ajuste_inventario aj2
      WHERE aj2.id_producto  = b.id_producto
        AND aj2.id_ubicacion = b.inv_id_ubicacion
        -- mismo segundo de creación (misma transacción SQL)
        AND aj2.created_at >= date_trunc('second', b.inv_created_at)
        AND aj2.created_at < date_trunc('second', b.inv_created_at) + interval '1 second'
      ORDER BY aj2.id DESC
      LIMIT 1
    ) aj ON TRUE
    LEFT JOIN app_dat_operaciones    op_aj  ON op_aj.id  = aj.id_operacion
    LEFT JOIN app_nom_tipo_operacion nto_aj ON nto_aj.id = op_aj.id_tipo_operacion
    -- Resolver ubicación del ajuste → almacén
    LEFT JOIN app_dat_layout_almacen aj_la  ON aj_la.id  = aj.id_ubicacion
    LEFT JOIN app_dat_almacen        aj_alm ON aj_alm.id = aj_la.id_almacen
    -- Resolver ubicación del inventario (cancelaciones) → almacén
    LEFT JOIN app_dat_layout_almacen inv_la  ON inv_la.id  = b.inv_id_ubicacion
    LEFT JOIN app_dat_almacen        inv_alm ON inv_alm.id = inv_la.id_almacen
    LEFT JOIN LATERAL (
      SELECT e.comentario
      FROM app_dat_estado_operacion e
      WHERE e.id_operacion = aj.id_operacion
        AND e.comentario IS NOT NULL
        AND TRIM(e.comentario) <> ''
      ORDER BY e.id DESC
      LIMIT 1
    ) est_aj ON aj.id_operacion IS NOT NULL
    WHERE b.id_recepcion IS NULL
      AND b.id_extraccion IS NULL
      AND b.id_control    IS NULL
  ),
  -- Marcador de ajuste vs cancelacion (para usar en UNION)
  solo_reajustes AS (
    SELECT *
    FROM reajustes_reales
    WHERE aj_id IS NULL  -- sin registro en ajuste = cancelación de operación
  ),
  solo_ajustes AS (
    SELECT *
    FROM reajustes_reales
    WHERE aj_id IS NOT NULL  -- con registro en ajuste = ajuste de inventario
  ),
  -- Dummy para compatibilidad de nombre
  reajustes AS (
    SELECT * FROM solo_reajustes
  ),
  ajustes AS (
    SELECT * FROM solo_ajustes
  ),
  con_tipo AS (
    -- Unir con app_dat_operaciones y app_nom_tipo_operacion
    SELECT
      co.*,
      op.id_tipo_operacion,
      op.uuid             AS op_uuid,
      -- Para apertura/cierre: anteponer TPV y datos de efectivo del turno
      CASE
        WHEN op.id_tipo_operacion IN (16, 17) THEN
          TRIM(BOTH E'\n' FROM CONCAT_WS(
            E'\n\n',
            NULLIF(
              CONCAT_WS(
                E'\n',
                CASE WHEN tpv_turno.denominacion IS NOT NULL
                  THEN 'TPV: ' || tpv_turno.denominacion END,
                CASE WHEN ct.efectivo_inicial IS NOT NULL
                  THEN 'Efectivo inicial: ' || ct.efectivo_inicial::TEXT END,
                CASE WHEN op.id_tipo_operacion = 17 AND ct.efectivo_esperado IS NOT NULL
                  THEN 'Efectivo esperado: ' || ct.efectivo_esperado::TEXT END,
                CASE WHEN op.id_tipo_operacion = 17 AND ct.efectivo_real IS NOT NULL
                  THEN 'Efectivo real: ' || ct.efectivo_real::TEXT END,
                CASE WHEN op.id_tipo_operacion = 17 AND ct.diferencia IS NOT NULL
                  THEN 'Diferencia: ' || ct.diferencia::TEXT END,
                CASE WHEN ct.maneja_inventario IS NOT NULL
                  THEN 'Maneja inventario: ' || CASE WHEN ct.maneja_inventario THEN 'Sí' ELSE 'No' END
                END
              ),
              ''
            ),
            op.observaciones
          ))
        ELSE op.observaciones
      END                 AS op_observaciones,
      nto.denominacion    AS tipo_op_nombre,

      -- Detalle de recepción / extracción
      orec.entregado_por  AS entregado_por,
      orec.recibido_por   AS recibido_por,
      oe.autorizado_por   AS autorizado_por,
      nme.denominacion    AS motivo,
      oe.observaciones    AS observaciones_extraccion,
      NULL::VARCHAR       AS comentario_completado,

      -- Ubicación: detalle (rp/ep/cp) → inventario (fallback frecuente)
      COALESCE(
        co.rp_id_ubicacion,
        co.ep_id_ubicacion,
        co.cp_id_ubicacion,
        co.inv_id_ubicacion
      ) AS id_ubicacion_detalle,

      -- Almacén via TPV (ventas) o turno (apertura/cierre)
      COALESCE(tpv.id_almacen, tpv_turno.id_almacen) AS tpv_id_almacen,
      COALESCE(tpv_alm.denominacion, tpv_turno_alm.denominacion) AS tpv_alm_nombre

    FROM con_operacion co
    INNER JOIN app_dat_operaciones    op  ON op.id  = co.id_op
    INNER JOIN app_nom_tipo_operacion nto ON nto.id = op.id_tipo_operacion

    LEFT JOIN app_dat_operacion_recepcion  orec ON orec.id_operacion = co.id_op
    LEFT JOIN app_dat_operacion_extraccion  oe   ON oe.id_operacion   = co.id_op
    LEFT JOIN app_nom_motivo_extraccion     nme  ON nme.id            = oe.id_motivo_operacion

    -- Venta: op → app_dat_operacion_venta → app_dat_tpv → almacén
    LEFT JOIN app_dat_operacion_venta  ov      ON ov.id_operacion = co.id_op
    LEFT JOIN app_dat_tpv              tpv     ON tpv.id = ov.id_tpv
    LEFT JOIN app_dat_almacen          tpv_alm ON tpv_alm.id = tpv.id_almacen

    -- Apertura/cierre: dos búsquedas por índice único, solo tipos 16 y 17.
    LEFT JOIN LATERAL (
      SELECT
        s.efectivo_inicial,
        s.efectivo_esperado,
        s.efectivo_real,
        s.diferencia,
        s.maneja_inventario,
        s.id_tpv
      FROM (
        SELECT
          ct2.efectivo_inicial,
          ct2.efectivo_esperado,
          ct2.efectivo_real,
          ct2.diferencia,
          ct2.maneja_inventario,
          ct2.id_tpv,
          ct2.id
        FROM app_dat_caja_turno ct2
        WHERE ct2.id_operacion_apertura = co.id_op
        UNION ALL
        SELECT
          ct2.efectivo_inicial,
          ct2.efectivo_esperado,
          ct2.efectivo_real,
          ct2.diferencia,
          ct2.maneja_inventario,
          ct2.id_tpv,
          ct2.id
        FROM app_dat_caja_turno ct2
        WHERE ct2.id_operacion_cierre = co.id_op
      ) s
      ORDER BY s.id DESC
      LIMIT 1
    ) ct ON op.id_tipo_operacion IN (16, 17)
    LEFT JOIN app_dat_tpv     tpv_turno     ON tpv_turno.id = ct.id_tpv
    LEFT JOIN app_dat_almacen tpv_turno_alm ON tpv_turno_alm.id = tpv_turno.id_almacen
  ),
  con_ubicacion AS (
    -- Resolver ubicación → almacén
    SELECT
      ct.*,
      la.id               AS la_id,
      la.denominacion     AS la_nombre,
      la.id_almacen       AS la_id_almacen,
      alm.denominacion    AS alm_nombre
    FROM con_tipo ct
    LEFT JOIN app_dat_layout_almacen la  ON la.id  = ct.id_ubicacion_detalle
    LEFT JOIN app_dat_almacen        alm ON alm.id = la.id_almacen
  ),
  con_proveedor AS (
    -- Resolver proveedor
    SELECT
      cu.*,
      prov.id             AS prov_id,
      prov.denominacion   AS prov_nombre
    FROM con_ubicacion cu
    LEFT JOIN app_dat_proveedor prov
      ON prov.id = COALESCE(cu.rp_id_proveedor, cu.inv_id_proveedor)
  ),
  filtrado AS (
    -- Un solo almacén resuelto: layout de ubicación → TPV.
    -- Evita el OR previo (incluir por TPV pero mostrar otro almacén / null).
    SELECT
      cp2.*,
      COALESCE(cp2.la_id_almacen, cp2.tpv_id_almacen) AS resolved_almacen_id,
      COALESCE(cp2.alm_nombre, cp2.tpv_alm_nombre) AS resolved_almacen_nombre
    FROM con_proveedor cp2
    WHERE (p_tipo_operacion_id IS NULL OR cp2.id_tipo_operacion = p_tipo_operacion_id)
      AND (
        p_id_almacen IS NULL
        OR COALESCE(cp2.la_id_almacen, cp2.tpv_id_almacen) = p_id_almacen
      )
  ),
  todos AS (
    -- Unir movimientos normales con reajustes / ajustes (también filtrados por almacén)
    SELECT
      f.inv_id, f.id_op, f.tipo_movimiento,
      f.id_tipo_operacion, f.tipo_op_nombre,
      f.rp_id, f.ep_id, f.cp_id,
      f.rp_cantidad, f.ep_cantidad, f.cp_cantidad,
      f.rp_precio_unitario, f.ep_precio_unitario,
      f.rp_costo_real, f.ep_importe_real,
      f.rp_created_at, f.ep_created_at, f.cp_created_at,
      f.inv_created_at,
      f.op_uuid, f.id_ubicacion_detalle,
      f.la_nombre,
      f.resolved_almacen_id AS la_id_almacen,
      f.resolved_almacen_nombre AS alm_nombre,
      f.prov_id, f.prov_nombre,
      f.op_observaciones,
      f.entregado_por, f.recibido_por, f.autorizado_por,
      f.motivo, f.observaciones_extraccion, f.comentario_completado,
      f.cantidad_inicial, f.cantidad_final, f.mov_id_presentacion, f.mov_id_conversion
    FROM filtrado f

    UNION ALL

    -- Cancelaciones de operación (sin ajuste en app_dat_ajuste_inventario)
    SELECT
      r.inv_id,
      NULL::BIGINT                            AS id_op,
      CASE WHEN r.mov_id_conversion IS NOT NULL THEN 'Conversión'
           ELSE 'Reajuste' END::VARCHAR       AS tipo_movimiento,
      NULL::BIGINT                            AS id_tipo_operacion,
      CASE WHEN r.mov_id_conversion IS NOT NULL THEN 'Cambio de presentacion'
           ELSE 'Reajuste de cancelación' END::VARCHAR AS tipo_op_nombre,
      NULL::BIGINT AS rp_id, NULL::BIGINT AS ep_id, NULL::BIGINT AS cp_id,
      NULL::NUMERIC AS rp_cantidad, NULL::NUMERIC AS ep_cantidad, NULL::NUMERIC AS cp_cantidad,
      NULL::NUMERIC AS rp_precio_unitario, NULL::NUMERIC AS ep_precio_unitario,
      NULL::NUMERIC AS rp_costo_real, NULL::NUMERIC AS ep_importe_real,
      NULL::TIMESTAMP WITH TIME ZONE AS rp_created_at,
      NULL::TIMESTAMP WITH TIME ZONE AS ep_created_at,
      NULL::TIMESTAMP WITH TIME ZONE AS cp_created_at,
      r.inv_created_at,
      NULL::UUID                              AS op_uuid,
      r.canc_id_ubicacion                    AS id_ubicacion_detalle,
      r.canc_la_nombre::VARCHAR               AS la_nombre,
      r.canc_la_id_almacen                    AS la_id_almacen,
      r.canc_alm_nombre::VARCHAR              AS alm_nombre,
      NULL::BIGINT                            AS prov_id,
      NULL::VARCHAR                           AS prov_nombre,
      NULL::VARCHAR                           AS op_observaciones,
      NULL::VARCHAR AS entregado_por, NULL::VARCHAR AS recibido_por,
      NULL::VARCHAR AS autorizado_por, NULL::VARCHAR AS motivo,
      NULL::VARCHAR AS observaciones_extraccion, NULL::VARCHAR AS comentario_completado,
      r.cantidad_inicial, r.cantidad_final, r.mov_id_presentacion, r.mov_id_conversion
    FROM reajustes r
    WHERE p_tipo_operacion_id IS NULL
      AND (p_id_almacen IS NULL OR r.canc_la_id_almacen = p_id_almacen)

    UNION ALL

    -- Ajustes de inventario (con registro en app_dat_ajuste_inventario)
    SELECT
      a.inv_id,
      a.aj_id_operacion                       AS id_op,
      'Ajuste'::VARCHAR                       AS tipo_movimiento,
      a.aj_id_tipo_operacion                  AS id_tipo_operacion,
      COALESCE(a.aj_tipo_op_nombre, 'Ajuste de inventario')::VARCHAR AS tipo_op_nombre,
      NULL::BIGINT AS rp_id, NULL::BIGINT AS ep_id, NULL::BIGINT AS cp_id,
      NULL::NUMERIC AS rp_cantidad, NULL::NUMERIC AS ep_cantidad, NULL::NUMERIC AS cp_cantidad,
      NULL::NUMERIC AS rp_precio_unitario, NULL::NUMERIC AS ep_precio_unitario,
      NULL::NUMERIC AS rp_costo_real, NULL::NUMERIC AS ep_importe_real,
      NULL::TIMESTAMP WITH TIME ZONE AS rp_created_at,
      NULL::TIMESTAMP WITH TIME ZONE AS ep_created_at,
      NULL::TIMESTAMP WITH TIME ZONE AS cp_created_at,
      a.inv_created_at,
      NULL::UUID                              AS op_uuid,
      a.aj_id_ubicacion                       AS id_ubicacion_detalle,
      a.aj_la_nombre::VARCHAR                 AS la_nombre,
      a.aj_la_id_almacen                      AS la_id_almacen,
      a.aj_alm_nombre::VARCHAR                AS alm_nombre,
      NULL::BIGINT                            AS prov_id,
      NULL::VARCHAR                           AS prov_nombre,
      a.aj_observaciones::VARCHAR             AS op_observaciones,
      NULL::VARCHAR AS entregado_por, NULL::VARCHAR AS recibido_por,
      NULL::VARCHAR AS autorizado_por, NULL::VARCHAR AS motivo,
      NULL::VARCHAR AS observaciones_extraccion,
      a.aj_comentario_completado::VARCHAR     AS comentario_completado,
      a.cantidad_inicial, a.cantidad_final, a.mov_id_presentacion, a.mov_id_conversion
    FROM ajustes a
    WHERE (p_tipo_operacion_id IS NULL OR a.aj_id_tipo_operacion = p_tipo_operacion_id)
      AND (p_id_almacen IS NULL OR a.aj_la_id_almacen = p_id_almacen)
  ),
  -- La página se materializa antes del log, el estado y la presentación.
  -- COUNT(*) OVER () ve todas las filas; LIMIT se aplica después de la ventana.
  pagina AS MATERIALIZED (
    SELECT
      t.*,
      COUNT(*) OVER ()::BIGINT AS total_count
    FROM todos t
    ORDER BY COALESCE(t.rp_created_at, t.ep_created_at, t.cp_created_at, t.inv_created_at) DESC
    LIMIT p_limit
    OFFSET p_offset
  )
  SELECT
    t.inv_id::BIGINT,
    t.id_op::BIGINT,
    t.tipo_movimiento::VARCHAR,
    t.id_tipo_operacion::BIGINT,
    t.tipo_op_nombre::VARCHAR,
    COALESCE(t.rp_cantidad,  t.ep_cantidad,  t.cp_cantidad, (t.cantidad_final - t.cantidad_inicial))::NUMERIC,
    COALESCE(t.rp_precio_unitario, t.ep_precio_unitario)::NUMERIC,
    t.rp_costo_real::NUMERIC,
    t.ep_importe_real::NUMERIC,
    COALESCE(t.rp_created_at, t.ep_created_at, t.cp_created_at, t.inv_created_at)::TIMESTAMP WITH TIME ZONE,
    t.op_uuid::UUID,
    t.id_ubicacion_detalle::BIGINT,
    t.la_nombre::VARCHAR,
    t.la_id_almacen::BIGINT,
    t.alm_nombre::VARCHAR,
    t.prov_id::BIGINT,
    t.prov_nombre::VARCHAR,
    t.op_observaciones::VARCHAR,
    t.entregado_por::VARCHAR,
    t.recibido_por::VARCHAR,
    t.autorizado_por::VARCHAR,
    t.motivo::VARCHAR,
    t.observaciones_extraccion::VARCHAR,
    COALESCE(t.comentario_completado, est_comp.comentario)::VARCHAR,
    t.cantidad_inicial::NUMERIC,
    t.cantidad_final::NUMERIC,
    eo.estado::SMALLINT,
    CASE
      WHEN t.id_op IS NULL     THEN 'Reajuste'::VARCHAR
      WHEN eo.estado = 1       THEN 'Pendiente'::VARCHAR
      WHEN eo.estado = 2       THEN 'Completada'::VARCHAR
      WHEN eo.estado = 3       THEN 'Devuelta'::VARCHAR
      WHEN eo.estado = 4       THEN 'Cancelada'::VARCHAR
      ELSE 'Desconocido'::VARCHAR
    END::VARCHAR,
    t.total_count,
    t.mov_id_presentacion::BIGINT,
    (pj.j->>'presentacion_nombre')::VARCHAR,
    (pj.j->>'presentacion_factor')::NUMERIC,
    (pj.j->>'cantidad_formateada')::TEXT,
    t.mov_id_conversion::BIGINT,
    (t.mov_id_conversion IS NOT NULL)::BOOLEAN,
    CASE
      WHEN t.tipo_op_nombre NOT ILIKE '%venta%' THEN NULL
      WHEN ml.accion = 'add_product' THEN 'Agregado a orden'
      WHEN ml.accion = 'update_quantity' AND (ml.detalle->>'delta')::numeric > 0 THEN 'Aumento de cantidad'
      WHEN ml.accion = 'update_quantity' AND (ml.detalle->>'delta')::numeric < 0 THEN 'Disminución de cantidad'
      ELSE 'Movimiento de venta'
    END::text,
    CASE WHEN ml.accion = 'update_quantity' THEN
      format('Cantidad modificada de %s a %s', ml.detalle->>'cantidad_anterior', ml.detalle->>'cantidad_nueva')
    END::text,
    CASE WHEN t.tipo_op_nombre ILIKE '%venta%' THEN ep_actual.cantidad END::numeric
  FROM pagina t
  LEFT JOIN public.app_dat_extraccion_productos ep_actual ON ep_actual.id = t.ep_id
  LEFT JOIN LATERAL (
    SELECT e.comentario
    FROM app_dat_estado_operacion e
    WHERE e.id_operacion = t.id_op
      AND e.comentario IS NOT NULL
      AND TRIM(e.comentario) <> ''
    ORDER BY e.id DESC
    LIMIT 1
  ) est_comp ON t.comentario_completado IS NULL
  LEFT JOIN LATERAL (
    SELECT l.accion, l.detalle
    FROM public.app_dat_log_modificacion_orden l
    WHERE l.id_operacion = t.id_op
      AND l.detalle->>'id_extraccion' = t.ep_id::text
      AND l.created_at = t.inv_created_at
      AND l.accion IN ('add_product', 'update_quantity')
    ORDER BY l.id DESC
    LIMIT 1
  ) ml ON TRUE
  LEFT JOIN LATERAL (
    SELECT est.estado
    FROM app_dat_estado_operacion est
    WHERE est.id_operacion = t.id_op
    ORDER BY est.id DESC
    LIMIT 1
  ) eo ON TRUE
  LEFT JOIN LATERAL (
    SELECT public.fn_presentacion_item_json(
             t.mov_id_presentacion,
             COALESCE(t.rp_cantidad, t.ep_cantidad, t.cp_cantidad,
                      (t.cantidad_final - t.cantidad_inicial))
           ) AS j
  ) pj ON TRUE
  ORDER BY COALESCE(t.rp_created_at, t.ep_created_at, t.cp_created_at, t.inv_created_at) DESC;

END;
$function$;

REVOKE ALL ON FUNCTION public.get_product_movements_v5(bigint, date, date, bigint, bigint, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_product_movements_v5(bigint, date, date, bigint, bigint, integer, integer) TO authenticated, service_role;

COMMIT;

NOTIFY pgrst, 'reload schema';

-- ── Paso 3. Comprobar ──────────────────────────────────────────────────────
-- A) Como postgres (debería ser ~40–60 ms y 8 filas). SECURITY DEFINER
--    evita el coste RLS de la API; el chequeo de tienda usa auth.uid().
-- EXPLAIN (ANALYZE, BUFFERS)
-- SELECT *
-- FROM public.get_product_movements_v5(
--   7973, DATE '2026-12-01', DATE '2026-12-03', NULL, NULL, 0, 500
-- );
--
-- B) Como authenticated CON el uuid del gerente/vendedor de la tienda 196
--    (sin JWT, check_user_has_access_to_tienda deniega y no mide el plan real):
-- BEGIN;
-- SELECT set_config('request.jwt.claim.sub', '<uuid-con-acceso-a-196>', true);
-- SET LOCAL ROLE authenticated;
-- EXPLAIN (ANALYZE, BUFFERS)
-- SELECT *
-- FROM public.get_product_movements_v5(
--   7973, DATE '2026-12-01', DATE '2026-12-03', NULL, NULL, 0, 500
-- );
-- ROLLBACK;
--
-- C) Repetir el curl del admin.

