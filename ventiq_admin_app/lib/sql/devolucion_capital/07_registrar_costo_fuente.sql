-- ============================================================================
-- 07_registrar_costo_fuente.sql
-- Plan: costos-recepcion-retorno-capital.md (C7)
--
-- Tras vincular recepción↔compra, atribuye quién pagó los costos adicionales
-- (transporte, aduana, etc.) escribiendo fdi_dat_recepcion_costo_fuente.
-- También rellena id_compra_recepcion en filas de costo aún sin vínculo.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_fdi_registrar_recepcion_costo_fuentes(
    p_id_compra_recepcion bigint,
    p_id_inversor         bigint,
    p_id_cuenta           bigint DEFAULT NULL,
    p_tipos_costo         bigint[] DEFAULT NULL,
    p_moneda              text DEFAULT 'USD',
    p_tasa_a_ref          numeric DEFAULT 1
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_link     record;
    v_moneda   text;
    v_tasa     numeric;
    v_filas    integer := 0;
    v_costos   integer := 0;
    v_sin_pagador integer := 0;
BEGIN
    IF p_id_compra_recepcion IS NULL THEN
        RAISE EXCEPTION 'COSTO_RECEPCION_LINK: p_id_compra_recepcion es obligatorio'
            USING ERRCODE = '22023';
    END IF;
    IF p_id_inversor IS NULL THEN
        RAISE EXCEPTION 'COSTO_RECEPCION_PAGADOR_REQUERIDO: indique el inversor que pagó el costo adicional'
            USING ERRCODE = '22023';
    END IF;

    v_moneda := upper(btrim(COALESCE(NULLIF(p_moneda, ''), 'USD')));
    IF v_moneda = '' THEN
        RAISE EXCEPTION 'COSTO_RECEPCION_MONEDA: moneda inválida' USING ERRCODE = '22023';
    END IF;

    v_tasa := COALESCE(p_tasa_a_ref, 1);
    IF v_tasa IS NULL OR NOT (v_tasa > 0) OR v_tasa >= 'Infinity'::numeric THEN
        RAISE EXCEPTION 'COSTO_RECEPCION_TASA: tasa_a_ref debe ser finita y > 0'
            USING ERRCODE = '22023';
    END IF;

    SELECT r.id, r.id_tienda, r.id_operacion, r.id_compra
      INTO v_link
      FROM public.fdi_dat_compra_recepcion r
     WHERE r.id = p_id_compra_recepcion;

    IF v_link.id IS NULL THEN
        RAISE EXCEPTION 'COSTO_RECEPCION_LINK: vínculo % no existe', p_id_compra_recepcion
            USING ERRCODE = 'P0002';
    END IF;

    IF auth.uid() IS NULL
       OR NOT COALESCE(public.fn_user_is_gerente_or_superadmin(v_link.id_tienda), false) THEN
        RAISE EXCEPTION 'COSTO_RECEPCION_PERMISO: sólo gerente o superadmin de la tienda %',
            v_link.id_tienda
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_inversor i
         WHERE i.id = p_id_inversor AND i.id_tienda = v_link.id_tienda
    ) THEN
        RAISE EXCEPTION 'COSTO_RECEPCION_INVERSOR: el inversor % no pertenece a la tienda %',
            p_id_inversor, v_link.id_tienda
            USING ERRCODE = '22023';
    END IF;

    IF p_id_cuenta IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM public.fdi_dat_cuenta c
             WHERE c.id = p_id_cuenta
               AND c.id_tienda = v_link.id_tienda
               AND c.id_inversor = p_id_inversor
        ) THEN
            RAISE EXCEPTION 'COSTO_RECEPCION_CUENTA: la cuenta % no es del inversor % en la tienda',
                p_id_cuenta, p_id_inversor
                USING ERRCODE = '22023';
        END IF;
    END IF;

    -- Atribuye el vínculo a costos de líneas de esta recepción que aún no lo tienen
    -- (los «otros costos» suelen nacer con id_compra_recepcion NULL).
    UPDATE public.app_dat_recepcion_producto_costo c
       SET id_compra_recepcion = v_link.id
      FROM public.app_dat_recepcion_productos rp
     WHERE c.id_recepcion_producto = rp.id
       AND rp.id_operacion = v_link.id_operacion
       AND c.id_compra_recepcion IS NULL
       AND c.revertido_at IS NULL
       AND c.monto_usd > 0
       AND (
            p_tipos_costo IS NULL
            OR c.id_tipo_costo = ANY (p_tipos_costo)
       );

    -- Cuántos costos vigentes del vínculo caen en el filtro
    SELECT count(*) INTO v_costos
      FROM public.app_dat_recepcion_producto_costo c
     WHERE c.id_compra_recepcion = v_link.id
       AND c.revertido_at IS NULL
       AND c.monto_usd > 0
       AND (
            p_tipos_costo IS NULL
            OR c.id_tipo_costo = ANY (p_tipos_costo)
       );

    IF v_costos = 0 THEN
        RETURN jsonb_build_object(
            'status', 'ok',
            'id_compra_recepcion', v_link.id,
            'fuentes_insertadas', 0,
            'costos_cubiertos', 0,
            'mensaje', 'sin costos adicionales que atribuir'
        );
    END IF;

    INSERT INTO public.fdi_dat_recepcion_costo_fuente (
        id_tienda,
        id_compra_recepcion,
        id_recepcion_producto_costo,
        id_recepcion_producto,
        id_compra_linea,
        id_inversor,
        id_cuenta,
        moneda,
        monto,
        tasa_a_ref,
        monto_eq_ref,
        created_by
    )
    SELECT v_link.id_tienda,
           v_link.id,
           c.id,
           c.id_recepcion_producto,
           crl.id_compra_linea,
           p_id_inversor,
           p_id_cuenta,
           v_moneda,
           round(c.monto_usd, 2),
           v_tasa,
           round(c.monto_usd * v_tasa, 2),
           auth.uid()
      FROM public.app_dat_recepcion_producto_costo c
      LEFT JOIN public.fdi_dat_compra_recepcion_linea crl
        ON crl.id_compra_recepcion = v_link.id
       AND crl.id_recepcion_producto = c.id_recepcion_producto
     WHERE c.id_compra_recepcion = v_link.id
       AND c.revertido_at IS NULL
       AND c.monto_usd > 0
       AND (
            p_tipos_costo IS NULL
            OR c.id_tipo_costo = ANY (p_tipos_costo)
       )
       AND NOT EXISTS (
            SELECT 1 FROM public.fdi_dat_recepcion_costo_fuente f
             WHERE f.id_recepcion_producto_costo = c.id
               AND f.id_inversor = p_id_inversor
               AND f.id_cuenta IS NOT DISTINCT FROM p_id_cuenta
       );

    GET DIAGNOSTICS v_filas = ROW_COUNT;

    -- C7: todo costo filtrado debe tener al menos una fuente
    SELECT count(*) INTO v_sin_pagador
      FROM public.app_dat_recepcion_producto_costo c
     WHERE c.id_compra_recepcion = v_link.id
       AND c.revertido_at IS NULL
       AND c.monto_usd > 0
       AND (
            p_tipos_costo IS NULL
            OR c.id_tipo_costo = ANY (p_tipos_costo)
       )
       AND NOT EXISTS (
            SELECT 1 FROM public.fdi_dat_recepcion_costo_fuente f
             WHERE f.id_recepcion_producto_costo = c.id
       );

    IF v_sin_pagador > 0 THEN
        RAISE EXCEPTION
            'COSTO_RECEPCION_PAGADOR_REQUERIDO: % costo(s) del vínculo % sin pagador FDI',
            v_sin_pagador, v_link.id
            USING ERRCODE = '22023';
    END IF;

    RETURN jsonb_build_object(
        'status', 'ok',
        'id_compra_recepcion', v_link.id,
        'id_inversor', p_id_inversor,
        'id_cuenta', p_id_cuenta,
        'fuentes_insertadas', v_filas,
        'costos_cubiertos', v_costos
    );
END;
$$;

COMMENT ON FUNCTION public.fn_fdi_registrar_recepcion_costo_fuentes(
    bigint, bigint, bigint, bigint[], text, numeric
) IS
    'Atribuye el pagador FDI (inversor/cuenta) a costos adicionales de una recepción vinculada a compra. Obliga C7.';

REVOKE ALL ON FUNCTION public.fn_fdi_registrar_recepcion_costo_fuentes(
    bigint, bigint, bigint, bigint[], text, numeric
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_registrar_recepcion_costo_fuentes(
    bigint, bigint, bigint, bigint[], text, numeric
) TO authenticated, service_role;
