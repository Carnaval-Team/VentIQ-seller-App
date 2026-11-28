-- ============================================================================
-- fix_listar_operaciones_inventario_totales_moneda.sql — H17
--
-- Entorno: newa primero; main con el pase (el cuerpo vivo de
-- `fn_listar_operaciones_inventario_new` era idéntico en ambas el 2026-11-28,
-- md5 bb8ef1625f875382341c21c437f4a448). Fecha: 2026-11-28.
--
-- Operaciones del Admin, ventas:
--   * el total salía de `importe_total` (NULL en toda venta producto-v1) o de
--     sumar `importe` de las líneas, que mezcla CUP con el equivalente CUP de
--     las líneas en otra moneda;
--   * `medios_pago` no traía la moneda;
--   * `detalles.items` no traía la moneda ni el importe nativo de la línea.
--
-- Regla (C13): las monedas no se suman; un total por moneda.
--
-- Cambios, todos aditivos (no cambia la firma ni el RETURNS TABLE):
--   1. Helper `fn_venta_totales_por_moneda(id_operacion)`:
--      - producto-v1: por `moneda_venta` de las líneas, Σ `importe_neto_nativo`
--        (nativo) y Σ `importe` (equivalente CUP);
--      - venta anterior: por `moneda` de los pagos, solo si alguno no es CUP
--        (Σ `monto` y Σ `monto_cup_equivalente`); solo CUP → NULL y el cliente
--        conserva el total de siempre.
--   2. `detalles.detalles_especificos.totales_moneda` = helper.
--   3. Items de venta: `moneda_venta`, `precio_unitario_neto_nativo`,
--      `importe_neto_nativo`, `tasa_cambio_cup`.
--   4. `medios_pago[]`: `moneda` (un elemento por medio + moneda).
-- La columna escalar `total` y el filtro `p_monto_exacto` no cambian.
--
-- Requiere las columnas multimoneda de `app_dat_extraccion_productos` y
-- `app_dat_pago_venta` (presentes en newa y main). Idempotente.
-- Rollback: fix_listar_operaciones_inventario_totales_moneda_rollback.sql
-- ============================================================================

CREATE OR REPLACE FUNCTION public.fn_venta_totales_por_moneda(p_id_operacion bigint)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
    WITH v AS (
        SELECT ov.version_monetaria
        FROM app_dat_operacion_venta ov
        WHERE ov.id_operacion = p_id_operacion
    ),
    lineas AS (
        SELECT COALESCE(NULLIF(UPPER(TRIM(ep.moneda_venta)), ''), 'CUP') AS moneda,
               SUM(COALESCE(ep.importe_neto_nativo, ep.importe, 0))      AS total,
               SUM(COALESCE(ep.importe, 0))                              AS equivalente_cup
        FROM app_dat_extraccion_productos ep
        WHERE ep.id_operacion = p_id_operacion
          AND EXISTS (SELECT 1 FROM v WHERE v.version_monetaria IS NOT NULL)
        GROUP BY 1
    ),
    pagos AS (
        SELECT COALESCE(NULLIF(UPPER(TRIM(pv.moneda)), ''), 'CUP')        AS moneda,
               SUM(COALESCE(pv.monto, 0))                                AS total,
               SUM(COALESCE(pv.monto_cup_equivalente, pv.monto, 0))      AS equivalente_cup
        FROM app_dat_pago_venta pv
        WHERE pv.id_operacion_venta = p_id_operacion
          AND NOT EXISTS (SELECT 1 FROM v WHERE v.version_monetaria IS NOT NULL)
        GROUP BY 1
    ),
    filas AS (
        SELECT * FROM lineas
        UNION ALL
        SELECT * FROM pagos WHERE EXISTS (SELECT 1 FROM pagos WHERE moneda <> 'CUP')
    )
    SELECT jsonb_agg(
               jsonb_build_object(
                   'moneda',          moneda,
                   'total',           ROUND(total, 2),
                   'equivalente_cup', ROUND(equivalente_cup, 2)
               )
               ORDER BY moneda <> 'CUP', moneda
           )
    FROM filas;
$$;

REVOKE ALL ON FUNCTION public.fn_venta_totales_por_moneda(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_venta_totales_por_moneda(bigint) TO authenticated;

DO $mig$
DECLARE
    d text;
    n text;
    -- Anclas (únicas en el cuerpo vivo) y lo que se añade tras cada una.
    a_total constant text := '''total'',          ov.importe_total,';
    x_total constant text :=
        ' ''totales_moneda'', public.fn_venta_totales_por_moneda(o.id),';
    a_item  constant text :=
        '''importe'',        COALESCE(ep.importe, ep.precio_unitario * ep.cantidad)';
    x_item  constant text :=
        ', ''moneda_venta'', ep.moneda_venta'
        || ', ''precio_unitario_neto_nativo'', ep.precio_unitario_neto_nativo'
        || ', ''importe_neto_nativo'', ep.importe_neto_nativo'
        || ', ''tasa_cambio_cup'', ep.tasa_cambio_cup';
    a_medio constant text := '''denominacion'', mp.denominacion,';
    x_medio constant text :=
        ' ''moneda'', COALESCE(NULLIF(UPPER(TRIM(pv.moneda)), ''''), ''CUP''),';
BEGIN
    d := pg_get_functiondef(
        'public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure
    );

    IF position(x_total in d) > 0
       AND position(x_item in d) > 0
       AND position(x_medio in d) > 0 THEN
        RAISE NOTICE 'H17: ya aplicado, no se toca';
        RETURN;
    END IF;

    IF position(x_total in d) > 0
       OR position(x_item in d) > 0
       OR position(x_medio in d) > 0 THEN
        RAISE EXCEPTION 'H17: aplicado a medias; revisar el cuerpo antes de seguir';
    END IF;

    IF (length(d) - length(replace(d, a_total, ''))) / length(a_total) <> 1
       OR (length(d) - length(replace(d, a_item, ''))) / length(a_item) <> 1
       OR (length(d) - length(replace(d, a_medio, ''))) / length(a_medio) <> 1 THEN
        RAISE EXCEPTION
          'H17: las anclas no son únicas o faltan (¿cuerpo distinto al de 2026-11-28?)';
    END IF;

    n := replace(d, a_total, a_total || x_total);
    n := replace(n, a_item,  a_item  || x_item);
    n := replace(n, a_medio, a_medio || x_medio);

    EXECUTE n;
    RAISE NOTICE 'H17: totales por moneda, moneda en items y en medios_pago';
END
$mig$;

NOTIFY pgrst, 'reload schema';

-- Verificación (solo lectura), newa: op 209 → [CUP 7125 / USD 5 (≈4750)].
-- SELECT public.fn_venta_totales_por_moneda(209);
