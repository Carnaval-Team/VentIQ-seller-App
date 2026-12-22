-- ============================================================================
-- 16_liquidaciones_inversion_devuelta.sql
--
-- Con inversores, la liquidación guarda monto_inversion = 0 en su detalle: el
-- capital vive en fdi_dat_inversor_devolucion. El listado de liquidaciones y
-- el «Ya liquidado en este período» del paso 1 mostraban Inversión 0.
--
-- fn_fdi_liquidaciones devuelve en cada detalle monto_inversion = capital
-- devuelto en esa moneda cuando el guardado es 0. No se escribe la columna:
-- fn_fdi_ajuste_correccion_liquidacion la lee para revertir depósitos.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_fdi_liquidaciones(
    p_id_tienda bigint,
    p_desde date DEFAULT NULL::date,
    p_hasta date DEFAULT NULL::date
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
    IF NOT public.fn_user_can_access_tienda(p_id_tienda) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    RETURN COALESCE((
        SELECT jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC)
        FROM (
            SELECT l.*,
                   c.nombre AS cuenta_destino, co.nombre::character varying AS concepto_destino,
                   (SELECT jsonb_agg(
                               to_jsonb(d) || jsonb_build_object(
                                   'monto_inversion',
                                   CASE WHEN COALESCE(d.monto_inversion, 0) > 0 THEN d.monto_inversion
                                        ELSE COALESCE((
                                            SELECT sum(iv.monto)
                                              FROM public.fdi_dat_inversor_devolucion iv
                                             WHERE iv.id_liquidacion = l.id
                                               AND iv.moneda = d.moneda), 0)
                                   END))
                      FROM public.fdi_dat_liquidacion_detalle d
                     WHERE d.id_liquidacion = l.id) AS detalle,
                   (SELECT count(*) FROM public.fdi_dat_liquidacion_orden lo
                    WHERE lo.id_liquidacion = l.id) AS ordenes_count
            FROM public.fdi_dat_liquidacion l
            JOIN public.fdi_dat_cuenta c   ON c.id = l.id_cuenta_destino
            JOIN public.fdi_dat_inversor co ON co.id = c.id_inversor AND co.id_tienda = c.id_tienda
            WHERE l.id_tienda = p_id_tienda
              AND (p_desde IS NULL OR l.created_at::date >= p_desde)
              AND (p_hasta IS NULL OR l.created_at::date <= p_hasta)
        ) x
    ), '[]'::jsonb);
END;
$function$;
