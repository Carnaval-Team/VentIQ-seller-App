-- ============================================================================
-- fix_listar_operaciones_inventario_totales_moneda_rollback.sql — H17
--
-- Retira de `fn_listar_operaciones_inventario_new` lo añadido por
-- fix_listar_operaciones_inventario_totales_moneda.sql y borra el helper.
-- Idempotente.
-- ============================================================================

DO $mig$
DECLARE
    d text;
    n text;
    x_total constant text :=
        ' ''totales_moneda'', public.fn_venta_totales_por_moneda(o.id),';
    x_item  constant text :=
        ', ''moneda_venta'', ep.moneda_venta'
        || ', ''precio_unitario_neto_nativo'', ep.precio_unitario_neto_nativo'
        || ', ''importe_neto_nativo'', ep.importe_neto_nativo'
        || ', ''tasa_cambio_cup'', ep.tasa_cambio_cup';
    x_medio constant text :=
        ' ''moneda'', COALESCE(NULLIF(UPPER(TRIM(pv.moneda)), ''''), ''CUP''),';
BEGIN
    d := pg_get_functiondef(
        'public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure
    );

    n := replace(replace(replace(d, x_total, ''), x_item, ''), x_medio, '');

    IF n <> d THEN
        EXECUTE n;
    END IF;
END
$mig$;

DROP FUNCTION IF EXISTS public.fn_venta_totales_por_moneda(bigint);

NOTIFY pgrst, 'reload schema';
