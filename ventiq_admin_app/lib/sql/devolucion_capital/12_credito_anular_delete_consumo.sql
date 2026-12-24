-- ============================================================================
-- 12_credito_anular_delete_consumo.sql
--
-- Al anular una compra pagada con crédito hay que quitar el `consumo`.
-- El trigger de 05 solo admitía INSERT y lanzaba «El crédito del proveedor
-- no se modifica» en DELETE. Se permite borrar filas `consumo` (reversión);
-- UPDATE sigue bloqueado; INSERT de alta/consumo sin cambios.
--
-- newa.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_fdi_proveedor_credito_guardar()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $function$
DECLARE
    v_saldo numeric;
BEGIN
    -- Append-only salvo revertir un consumo (anular compra que usó crédito).
    IF TG_OP = 'UPDATE' THEN
        RAISE EXCEPTION 'El crédito del proveedor no se modifica' USING ERRCODE = '22023';
    END IF;

    IF TG_OP = 'DELETE' THEN
        IF OLD.tipo <> 'consumo' THEN
            RAISE EXCEPTION 'El crédito del proveedor no se modifica' USING ERRCODE = '22023';
        END IF;
        RETURN OLD;
    END IF;

    -- INSERT
    SELECT COALESCE(sum(CASE WHEN c.tipo = 'alta' THEN c.monto ELSE -c.monto END), 0)
      INTO v_saldo
      FROM public.fdi_dat_proveedor_credito c
     WHERE c.id_tienda = NEW.id_tienda
       AND c.id_proveedor = NEW.id_proveedor
       AND c.moneda = NEW.moneda;
    IF NEW.tipo = 'consumo' AND v_saldo < NEW.monto THEN
        RAISE EXCEPTION 'El crédito del proveedor no alcanza: hay % y se usan %',
            v_saldo, NEW.monto USING ERRCODE = '22023';
    END IF;
    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.fn_fdi_proveedor_credito_guardar()
    FROM PUBLIC, anon, authenticated;

DO $verify$
BEGIN
    IF position('OLD.tipo <> ''consumo''' IN
        (SELECT prosrc FROM pg_proc
          WHERE oid = 'public.fn_fdi_proveedor_credito_guardar()'::regprocedure)
    ) = 0 THEN
        RAISE EXCEPTION '12: el trigger no permite DELETE de consumo';
    END IF;
END;
$verify$;

COMMIT;
