-- Revierte sql_updates/cxc_solicitud_aprobacion.sql.
-- Restaura las firmas previas de listar/saldo/historial.
-- No borra ventas CxC ya creadas.

BEGIN;

DROP FUNCTION IF EXISTS public.fn_cxc_solicitud_por_operacion(bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_solicitud_listar_pendientes(bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_solicitud_denegar(bigint, text);
DROP FUNCTION IF EXISTS public.fn_cxc_solicitud_aprobar(bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_solicitud_offline(bigint, bigint, bigint, text, text);
DROP FUNCTION IF EXISTS public.fn_cxc_solicitud_crear(bigint, bigint, bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_notificar_solicitud(bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_asegurar_cliente(bigint, text, text);
DROP FUNCTION IF EXISTS public.fn_cxc_tpv_config_leer(bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_tpv_configurar(bigint, boolean, text);
DROP FUNCTION IF EXISTS public.fn_cxc_hash_llave(text);
DROP FUNCTION IF EXISTS public.fn_cxc_venta_en_cartera(bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_puede_configurar_tpv(bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_usuario_tpv_tienda(bigint);
DROP FUNCTION IF EXISTS public.fn_cxc_puede_aprobar(bigint);

DROP TABLE IF EXISTS public.app_dat_cxc_solicitud;

ALTER TABLE public.app_dat_tpv DROP COLUMN IF EXISTS llave_maestra_cxc;
ALTER TABLE public.app_dat_tpv DROP COLUMN IF EXISTS puede_crear_solicitud_cxc;

CREATE OR REPLACE FUNCTION public.fn_cxc_listar_clientes(p_id_tienda bigint)
RETURNS TABLE(
  id_cliente bigint,
  nombre_completo character varying,
  telefono character varying,
  codigo_cliente character varying,
  bloqueado_cxc boolean,
  saldo_pendiente numeric,
  ordenes_pendientes bigint,
  fecha_mas_antigua timestamp with time zone
)
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT
    c.id,
    c.nombre_completo,
    c.telefono,
    c.codigo_cliente,
    c.bloqueado_cxc,
    SUM(ov.importe_total - COALESCE(pv.abonado, 0)) AS saldo_pendiente,
    COUNT(DISTINCT ov.id_operacion) AS ordenes_pendientes,
    MIN(o.created_at) AS fecha_mas_antigua
  FROM public.app_dat_operacion_venta ov
  JOIN public.app_dat_operaciones o ON o.id = ov.id_operacion
  JOIN public.app_dat_cliente_cxc c ON c.id = ov.id_cliente_cxc
  LEFT JOIN LATERAL (
    SELECT SUM(pv.monto) AS abonado
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = ov.id_operacion
  ) pv ON true
  WHERE c.id_tienda = p_id_tienda
    AND ov.es_pagada = false
    AND ov.id_cliente_cxc IS NOT NULL
  GROUP BY c.id, c.nombre_completo, c.telefono, c.codigo_cliente, c.bloqueado_cxc
  HAVING SUM(ov.importe_total - COALESCE(pv.abonado, 0)) > 0
  ORDER BY saldo_pendiente DESC;
$$;

CREATE OR REPLACE FUNCTION public.fn_cxc_saldo_cliente(p_id_cliente bigint)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT COALESCE(SUM(
    ov.importe_total - COALESCE((
      SELECT SUM(pv.monto) FROM public.app_dat_pago_venta pv
      WHERE pv.id_operacion_venta = ov.id_operacion
    ), 0)
  ), 0)
  FROM public.app_dat_operacion_venta ov
  WHERE ov.id_cliente_cxc = p_id_cliente
    AND ov.es_pagada = false;
$$;

DROP FUNCTION IF EXISTS public.fn_cxc_historial_cliente(bigint);

CREATE OR REPLACE FUNCTION public.fn_cxc_historial_cliente(p_id_cliente bigint)
RETURNS TABLE(
  id_operacion bigint,
  fecha timestamp with time zone,
  denominacion character varying,
  importe_total numeric,
  abonado numeric,
  saldo numeric,
  es_pagada boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT
    ov.id_operacion,
    o.created_at AS fecha,
    ov.denominacion,
    ov.importe_total,
    COALESCE(pv.abonado, 0) AS abonado,
    ov.importe_total - COALESCE(pv.abonado, 0) AS saldo,
    ov.es_pagada
  FROM public.app_dat_operacion_venta ov
  JOIN public.app_dat_operaciones o ON o.id = ov.id_operacion
  LEFT JOIN LATERAL (
    SELECT SUM(pv.monto) AS abonado
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = ov.id_operacion
  ) pv ON true
  WHERE ov.id_cliente_cxc = p_id_cliente
  ORDER BY o.created_at DESC;
$$;

COMMIT;
