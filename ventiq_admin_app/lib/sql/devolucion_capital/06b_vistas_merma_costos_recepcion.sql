-- ============================================================================
-- 06b_vistas_merma_costos_recepcion.sql
-- Vistas de lectura sobre el esquema 06.
-- ============================================================================

-- Devoluciones: exponer tipo_origen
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
    'Devoluciones de capital declaradas (venta, merma o costo_recepcion), con inversor, periodo y destino.';

REVOKE ALL ON public.fdi_v_devolucion_capital FROM PUBLIC;
GRANT SELECT ON public.fdi_v_devolucion_capital TO anon, authenticated, service_role;

-- Capital pendiente de compra: solo resta devoluciones de venta y merma
-- (ambas reducen el aporte de la línea). costo_recepcion va en su vista.
DROP VIEW IF EXISTS public.fdi_v_capital_pendiente;
CREATE VIEW public.fdi_v_capital_pendiente
WITH (security_invoker = true) AS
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
       COALESCE(dev.devuelto, 0) AS devuelto,
       al.aporte_linea - COALESCE(dev.devuelto, 0) AS pendiente
  FROM public.fdi_v_aporte_linea al
  LEFT JOIN public.fdi_dat_inversor i
    ON i.id = al.id_inversor AND i.id_tienda = al.id_tienda
  LEFT JOIN (
      SELECT d.id_compra_linea,
             d.id_aporte,
             d.id_pago,
             sum(d.monto) AS devuelto
        FROM public.fdi_dat_inversor_devolucion d
       WHERE d.tipo_origen IN ('venta', 'merma')
       GROUP BY d.id_compra_linea, d.id_aporte, d.id_pago
  ) dev
    ON dev.id_compra_linea = al.id_compra_linea
   AND dev.id_aporte IS NOT DISTINCT FROM al.id_aporte
   AND dev.id_pago IS NOT DISTINCT FROM al.id_pago;

COMMENT ON VIEW public.fdi_v_capital_pendiente IS
    'Capital de compra por fuente y línea: pendiente = aporte_linea − Σ devoluciones venta/merma.';

REVOKE ALL ON public.fdi_v_capital_pendiente FROM PUBLIC;
GRANT SELECT ON public.fdi_v_capital_pendiente TO anon, authenticated, service_role;

-- Costos adicionales de recepción: lo pagado vs lo ya devuelto
DROP VIEW IF EXISTS public.fdi_v_recepcion_costo_pendiente;
CREATE VIEW public.fdi_v_recepcion_costo_pendiente
WITH (security_invoker = true) AS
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
       COALESCE(dev.devuelto, 0) AS devuelto,
       f.monto_eq_ref - COALESCE(dev.devuelto, 0) AS pendiente,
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
      SELECT d.id_compra_linea,
             d.id_inversor,
             d.moneda,
             sum(d.monto) AS devuelto
        FROM public.fdi_dat_inversor_devolucion d
       WHERE d.tipo_origen = 'costo_recepcion'
       GROUP BY d.id_compra_linea, d.id_inversor, d.moneda
  ) dev
    ON dev.id_compra_linea IS NOT DISTINCT FROM f.id_compra_linea
   AND dev.id_inversor = f.id_inversor
   AND dev.moneda = f.moneda
 WHERE rpc.revertido_at IS NULL;

COMMENT ON VIEW public.fdi_v_recepcion_costo_pendiente IS
    'Capital de costos adicionales de recepción por pagador: pendiente = monto_eq_ref − Σ devoluciones costo_recepcion. Omite costos revertidos.';

REVOKE ALL ON public.fdi_v_recepcion_costo_pendiente FROM PUBLIC;
GRANT SELECT ON public.fdi_v_recepcion_costo_pendiente TO anon, authenticated, service_role;

-- Merma vigente por tanque menos unidades ya cubiertas como capital (tipo merma)
DROP VIEW IF EXISTS public.fdi_v_merma_capital_pendiente;
CREATE VIEW public.fdi_v_merma_capital_pendiente
WITH (security_invoker = true) AS
WITH merma AS (
    SELECT m.id_tienda,
           m.id_producto,
           public.fn_combustible_normalizar(m.isotanque) AS isotanque,
           sum(m.cantidad) AS merma_vigente
      FROM public.fdi_dat_combustible_movimiento m
      LEFT JOIN LATERAL (
            SELECT eo.estado
              FROM public.app_dat_estado_operacion eo
             WHERE eo.id_operacion = m.id_operacion
             ORDER BY eo.id DESC
             LIMIT 1
      ) e ON true
     WHERE m.tipo = 'merma'
       AND public.fn_combustible_normalizar(m.isotanque) IS NOT NULL
       AND public.fn_combustible_normalizar(m.isotanque) <> 'SIN ASIGNAR'
       AND COALESCE(e.estado, 0) NOT IN (3, 4)
     GROUP BY m.id_tienda, m.id_producto, public.fn_combustible_normalizar(m.isotanque)
),
cubierta AS (
    SELECT d.id_tienda,
           lc.id_producto,
           public.fn_combustible_normalizar(d.isotanque) AS isotanque,
           sum(d.cantidad) AS unidades_cubiertas
      FROM public.fdi_dat_inversor_devolucion d
      JOIN public.fdi_dat_liquidacion_combustible lc
        ON lc.id_liquidacion = d.id_liquidacion
     WHERE d.tipo_origen = 'merma'
     GROUP BY d.id_tienda, lc.id_producto, public.fn_combustible_normalizar(d.isotanque)
)
SELECT m.id_tienda,
       m.id_producto,
       m.isotanque,
       m.merma_vigente,
       COALESCE(c.unidades_cubiertas, 0) AS unidades_cubiertas,
       GREATEST(m.merma_vigente - COALESCE(c.unidades_cubiertas, 0), 0) AS unidades_pendientes
  FROM merma m
  LEFT JOIN cubierta c
    ON c.id_tienda = m.id_tienda
   AND c.id_producto = m.id_producto
   AND c.isotanque = m.isotanque;

COMMENT ON VIEW public.fdi_v_merma_capital_pendiente IS
    'Unidades de merma vigente por isotanque aún no cubiertas como devolución de capital (tipo_origen=merma).';

REVOKE ALL ON public.fdi_v_merma_capital_pendiente FROM PUBLIC;
GRANT SELECT ON public.fdi_v_merma_capital_pendiente TO anon, authenticated, service_role;
