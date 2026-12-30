-- Parche: la solicitud de CxC avisa a dueño, gerente y supervisor.
-- `fn_crear_notificacion` atrapa el error y devolvía success=false; el PERFORM
-- anterior lo ignoraba y la solicitud quedaba sin aviso.
-- Idempotente. Aplicar en newa después de cxc_solicitud_aprobacion.sql.
-- No aplicar en main desde el agente.

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_cxc_notificar_solicitud(p_id_solicitud bigint)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_sol public.app_dat_cxc_solicitud%ROWTYPE;
  v_user uuid;
  v_cliente text;
  v_aviso jsonb;
  v_enviados integer := 0;
BEGIN
  SELECT * INTO v_sol FROM public.app_dat_cxc_solicitud WHERE id = p_id_solicitud;
  IF v_sol.id IS NULL THEN
    RETURN;
  END IF;
  SELECT c.nombre_completo INTO v_cliente
    FROM public.app_dat_cliente_cxc c
   WHERE c.id = v_sol.id_cliente_cxc;

  FOR v_user IN
    SELECT DISTINCT u
      FROM (
        SELECT d.uuid AS u FROM public.app_dat_dueno d WHERE d.id_tienda = v_sol.id_tienda
        UNION ALL
        SELECT g.uuid FROM public.app_dat_gerente g WHERE g.id_tienda = v_sol.id_tienda
        UNION ALL
        SELECT s.uuid FROM public.app_dat_supervisor s WHERE s.id_tienda = v_sol.id_tienda
      ) x
     WHERE u IS NOT NULL
  LOOP
    v_aviso := public.fn_crear_notificacion(
      p_user_id := v_user,
      p_tipo := 'venta',
      p_titulo := 'Solicitud de cuenta por cobrar',
      p_mensaje := 'Hay una solicitud de CxC de ' || COALESCE(v_cliente, 'un cliente')
        || ' por ' || trim(to_char(v_sol.monto, '999999990.00')) || '.',
      p_data := jsonb_build_object(
        'id_solicitud', v_sol.id,
        'id_operacion', v_sol.id_operacion,
        'id_tienda', v_sol.id_tienda
      ),
      p_prioridad := 'alta',
      p_accion := '/cuentas-por-cobrar'
    );
    IF COALESCE((v_aviso->>'success')::boolean, false) IS NOT TRUE THEN
      RAISE EXCEPTION 'NO_SE_PUDO_NOTIFICAR_CXC: %',
        COALESCE(v_aviso->>'error', v_aviso::text);
    END IF;
    v_enviados := v_enviados + 1;
  END LOOP;

  IF v_enviados = 0 THEN
    RAISE EXCEPTION 'NO_HAY_DESTINATARIO_CXC';
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.fn_cxc_notificar_solicitud(bigint) TO authenticated;

COMMIT;
