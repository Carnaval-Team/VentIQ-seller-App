-- Añade inversor a las claves de fn_fdi_reporte_caja (dona del resumen FDI).
-- Antes solo venía «Principal · medio» y no se distinguían inversores.

CREATE OR REPLACE FUNCTION public.fn_fdi_reporte_caja(p_id_tienda bigint)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_ventana integer := 30;
    v_desde   date    := CURRENT_DATE - 30;
    v_hasta   date    := CURRENT_DATE;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_access_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    RETURN (
        WITH claves AS (
            SELECT s.id_cuenta,
                   s.id_medio_pago,
                   s.moneda,
                   s.saldo,
                   c.nombre AS cuenta,
                   c.id_inversor,
                   COALESCE(i.nombre, 'Sin inversor') AS inversor,
                   COALESCE(mp.denominacion, 'Medio ' || s.id_medio_pago::text) AS medio_pago
              FROM public.fdi_dat_saldo s
              JOIN public.fdi_dat_cuenta c  ON c.id = s.id_cuenta
              LEFT JOIN public.fdi_dat_inversor i
                     ON i.id = c.id_inversor AND i.id_tienda = c.id_tienda
              LEFT JOIN public.app_nom_medio_pago mp ON mp.id = s.id_medio_pago
             WHERE s.id_tienda = p_id_tienda
        ),
        reservado AS (
            SELECT r.id_cuenta, r.id_medio_pago, r.moneda,
                   COALESCE(sum(r.monto), 0) AS reservado
              FROM public.fdi_dat_compra_reserva r
             WHERE r.id_tienda = p_id_tienda
               AND r.estado = 'activa'
             GROUP BY 1, 2, 3
        ),
        actividad AS (
            SELECT m.id_cuenta, m.id_medio_pago, m.moneda,
                   count(*) AS n_total,
                   count(*) FILTER (WHERE m.created_at::date >= v_desde) AS n_periodo,
                   COALESCE(sum(m.monto) FILTER (WHERE m.created_at::date >= v_desde), 0) AS ejecutado
              FROM public.fdi_dat_movimiento m
             WHERE m.id_tienda = p_id_tienda
             GROUP BY 1, 2, 3
        ),
        filas AS (
            SELECT k.id_cuenta,
                   k.cuenta,
                   k.id_inversor,
                   k.inversor,
                   k.id_medio_pago,
                   k.medio_pago,
                   k.moneda,
                   k.saldo,
                   COALESCE(r.reservado, 0) AS reservado,
                   round(k.saldo - COALESCE(r.reservado, 0), 2) AS disponible,
                   COALESCE(a.n_total, 0)   AS n_movimientos,
                   COALESCE(a.n_periodo, 0) AS n_movimientos_periodo,
                   round(COALESCE(a.ejecutado, 0), 2) AS ejecutado_periodo
              FROM claves k
              LEFT JOIN reservado r
                     ON r.id_cuenta = k.id_cuenta
                    AND r.id_medio_pago = k.id_medio_pago
                    AND r.moneda = k.moneda
              LEFT JOIN actividad a
                     ON a.id_cuenta = k.id_cuenta
                    AND a.id_medio_pago = k.id_medio_pago
                    AND a.moneda = k.moneda
        )
        SELECT jsonb_build_object(
            'id_tienda', p_id_tienda,
            'ventana_dias', v_ventana,
            'desde', v_desde,
            'hasta', v_hasta,
            'claves', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                           'id_cuenta', f.id_cuenta,
                           'cuenta', f.cuenta,
                           'id_inversor', f.id_inversor,
                           'inversor', f.inversor,
                           'id_medio_pago', f.id_medio_pago,
                           'medio_pago', f.medio_pago,
                           'moneda', f.moneda,
                           'saldo', f.saldo,
                           'reservado', f.reservado,
                           'disponible', f.disponible,
                           'n_movimientos', f.n_movimientos,
                           'n_movimientos_periodo', f.n_movimientos_periodo,
                           'ejecutado_periodo', f.ejecutado_periodo)
                       ORDER BY f.inversor, f.id_cuenta, f.id_medio_pago, f.moneda)
                  FROM filas f
            ), '[]'::jsonb),
            'totales_por_moneda', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                           'moneda', t.moneda,
                           'saldo', t.saldo,
                           'reservado', t.reservado,
                           'disponible', t.disponible,
                           'ejecutado_periodo', t.ejecutado_periodo)
                       ORDER BY t.moneda)
                  FROM (
                        SELECT moneda,
                               round(sum(saldo), 2) AS saldo,
                               round(sum(reservado), 2) AS reservado,
                               round(sum(disponible), 2) AS disponible,
                               round(sum(ejecutado_periodo), 2) AS ejecutado_periodo
                          FROM filas
                         GROUP BY moneda
                  ) t
            ), '[]'::jsonb)
        )
    );
END;
$$;

REVOKE ALL ON FUNCTION public.fn_fdi_reporte_caja(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_reporte_caja(bigint) TO authenticated;
