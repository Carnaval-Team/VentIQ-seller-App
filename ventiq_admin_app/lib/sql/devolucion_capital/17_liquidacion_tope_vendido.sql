-- ============================================================================
-- 17_liquidacion_tope_vendido.sql
--
-- Con inversores, monto_inversion del detalle queda en 0 y la RPC ya no veía
-- el capital al validar inversión + ganancia ≤ vendido. La pantalla tomaba la
-- ganancia del reporte (precio promedio) y el capital de las compras: en newa
-- la liquidación 40 repartió 21 572.97 CUP y 25.37 USD más de lo cobrado.
--
-- fn_fdi_crear_liquidacion valida, por moneda y después de registrar el
-- capital, que capital devuelto + ganancia retirada no pase de lo vendido.
-- Requiere 13. Idempotente.
-- ============================================================================

DO $patch$
DECLARE
    v text;
    v_nueva text;
    v_ancla text := E'    INSERT INTO public.fdi_dat_liquidacion_orden (id_liquidacion, id_operacion_venta)\n    SELECT v_id_liquidacion, e.id FROM _fdi_elig e;';
BEGIN
    v := pg_get_functiondef(
        'public.fn_fdi_crear_liquidacion(bigint,date,date,text,bigint,jsonb,numeric,boolean,text,uuid,boolean)'::regprocedure);
    IF position('LIQUIDACION_EXCEDE_VENDIDO' IN v) > 0 THEN
        RETURN;
    END IF;
    v := replace(v, E'\r\n', E'\n');
    IF position(v_ancla IN v) = 0 THEN
        RAISE EXCEPTION '17: no encuentro el ancla en fn_fdi_crear_liquidacion';
    END IF;
    v_nueva := replace(v, v_ancla,
        E'    PERFORM 1\n' ||
        E'      FROM (\n' ||
        E'          SELECT d.moneda,\n' ||
        E'                 sum(d.monto_vendido) AS vendido,\n' ||
        E'                 sum(d.monto_ganancia_retirada) AS ganancia,\n' ||
        E'                 COALESCE((SELECT sum(iv.monto) FROM public.fdi_dat_inversor_devolucion iv\n' ||
        E'                            WHERE iv.id_liquidacion = v_id_liquidacion AND iv.moneda = d.moneda), 0) AS capital\n' ||
        E'            FROM public.fdi_dat_liquidacion_detalle d\n' ||
        E'           WHERE d.id_liquidacion = v_id_liquidacion\n' ||
        E'           GROUP BY d.moneda\n' ||
        E'      ) t\n' ||
        E'     WHERE t.capital + t.ganancia > t.vendido + 0.05;\n' ||
        E'    IF FOUND THEN\n' ||
        E'        RAISE EXCEPTION ''LIQUIDACION_EXCEDE_VENDIDO: el capital más la ganancia supera lo vendido en %'',\n' ||
        E'            (SELECT string_agg(format(''%s (capital %s + ganancia %s > vendido %s)'', t.moneda, t.capital, t.ganancia, t.vendido), '', '')\n' ||
        E'               FROM (SELECT d.moneda, sum(d.monto_vendido) AS vendido, sum(d.monto_ganancia_retirada) AS ganancia,\n' ||
        E'                            COALESCE((SELECT sum(iv.monto) FROM public.fdi_dat_inversor_devolucion iv\n' ||
        E'                                       WHERE iv.id_liquidacion = v_id_liquidacion AND iv.moneda = d.moneda), 0) AS capital\n' ||
        E'                       FROM public.fdi_dat_liquidacion_detalle d\n' ||
        E'                      WHERE d.id_liquidacion = v_id_liquidacion\n' ||
        E'                      GROUP BY d.moneda) t\n' ||
        E'              WHERE t.capital + t.ganancia > t.vendido + 0.05)\n' ||
        E'            USING ERRCODE = ''22023'';\n' ||
        E'    END IF;\n\n' ||
        v_ancla);
    EXECUTE v_nueva;
END;
$patch$;
