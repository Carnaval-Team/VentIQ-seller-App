-- Rollback de 06b_vistas_merma_costos_recepcion.sql
-- Restaura las vistas de la fase 03 (sin tipo_origen / sin vistas nuevas).

DROP VIEW IF EXISTS public.fdi_v_merma_capital_pendiente;
DROP VIEW IF EXISTS public.fdi_v_recepcion_costo_pendiente;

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
       GROUP BY d.id_compra_linea, d.id_aporte, d.id_pago
  ) dev
    ON dev.id_compra_linea = al.id_compra_linea
   AND dev.id_aporte IS NOT DISTINCT FROM al.id_aporte
   AND dev.id_pago IS NOT DISTINCT FROM al.id_pago;

COMMENT ON VIEW public.fdi_v_capital_pendiente IS
    'Capital de cada fuente sobre cada línea, lo ya devuelto y lo que falta. pendiente = aporte_linea − Σ devoluciones.';

REVOKE ALL ON public.fdi_v_capital_pendiente FROM PUBLIC;
GRANT SELECT ON public.fdi_v_capital_pendiente TO anon, authenticated, service_role;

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
    'Devoluciones de capital declaradas, con inversor, periodo y destino. No recalcula: lee la fila.';

REVOKE ALL ON public.fdi_v_devolucion_capital FROM PUBLIC;
GRANT SELECT ON public.fdi_v_devolucion_capital TO anon, authenticated, service_role;
