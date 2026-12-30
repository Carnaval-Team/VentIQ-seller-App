-- Lista de clientes CxC para el TPV.
-- El vendedor solo puede fiar a un cliente que ya exista en app_dat_cliente_cxc
-- o que se cree ahí con fn_cxc_asegurar_cliente. Esta RPC entrega el padrón
-- completo de la tienda, no solo los que tienen saldo.
-- Idempotente. Aplicar en newa. No aplicar en main desde el agente.

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_cxc_listar_clientes_tpv(p_id_tienda bigint)
RETURNS TABLE (
  id bigint,
  codigo_cliente character varying,
  nombre_completo character varying,
  telefono character varying,
  bloqueado_cxc boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NOT COALESCE(public.fn_cxc_usuario_tpv_tienda(p_id_tienda), false) THEN
    RAISE EXCEPTION 'SIN_ACCESO_TIENDA';
  END IF;

  RETURN QUERY
  SELECT
    c.id,
    c.codigo_cliente,
    c.nombre_completo,
    c.telefono,
    c.bloqueado_cxc
  FROM public.app_dat_cliente_cxc c
  WHERE c.id_tienda = p_id_tienda
  ORDER BY c.nombre_completo, c.id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.fn_cxc_listar_clientes_tpv(bigint) TO authenticated;

COMMIT;
