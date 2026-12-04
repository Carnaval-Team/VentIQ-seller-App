-- ============================================================================
-- 05_credito_proveedor_rollback.sql
-- Quita el crédito del proveedor si no hay movimientos ni compras cerradas.
-- No ejecutar mientras la fase esté en uso. Si un reemplazo no pega, aborta.
-- ============================================================================

BEGIN;

DO $niega$
BEGIN
    IF EXISTS (SELECT 1 FROM public.fdi_dat_proveedor_credito)
       OR EXISTS (SELECT 1 FROM public.fdi_dat_compra_pago WHERE origen = 'wallet_proveedor')
       OR EXISTS (SELECT 1 FROM public.fdi_dat_compra WHERE cierre_credito) THEN
        RAISE EXCEPTION 'Hay crédito, pagos wallet_proveedor o compras cerradas: no se deshace';
    END IF;
END;
$niega$;

DO $desenganche$
DECLARE
    v text;
    v_nueva text;
    v_bloque text;
BEGIN
    v_bloque :=
        '    v_cubierto := v_cubierto + COALESCE((' || E'\n' ||
        '        SELECT sum(monto_eq_total) FROM public.fdi_dat_compra_pago' || E'\n' ||
        '         WHERE id_compra = p_id_compra AND origen = ''wallet_proveedor''), 0);' || E'\n\n';
    v := pg_get_functiondef('public.fn_fdi_compra_reservar(bigint,jsonb,uuid)'::regprocedure);
    v_nueva := replace(v, v_bloque, '');
    IF v_nueva = v THEN
        RAISE EXCEPTION 'No encontré el descuento del crédito en la reserva';
    END IF;
    EXECUTE v_nueva;

    v_bloque :=
        '    v_total := v_total + COALESCE((' || E'\n' ||
        '        SELECT sum(monto_eq_total) FROM public.fdi_dat_compra_pago' || E'\n' ||
        '         WHERE id_compra = p_id_compra AND origen = ''wallet_proveedor''), 0);' || E'\n\n';
    v := pg_get_functiondef('public.fn_fdi_compra_pagar(bigint,numeric)'::regprocedure);
    v_nueva := replace(v, v_bloque, '');
    IF v_nueva = v THEN
        RAISE EXCEPTION 'No encontré el descuento del crédito en el pago';
    END IF;
    EXECUTE v_nueva;

    IF position('wallet_proveedor' IN pg_get_functiondef('public.fn_fdi_compra_reservar(bigint,jsonb,uuid)'::regprocedure)) > 0
       OR position('wallet_proveedor' IN pg_get_functiondef('public.fn_fdi_compra_pagar(bigint,numeric)'::regprocedure)) > 0 THEN
        RAISE EXCEPTION 'El crédito siguió dentro de la reserva o del pago';
    END IF;
END;
$desenganche$;

CREATE OR REPLACE FUNCTION public.fn_fdi_pago_coherente()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $function$
DECLARE
    v_modo text;
BEGIN
    SELECT c.modo_liquidacion INTO v_modo
      FROM public.fdi_dat_compra c
     WHERE c.id = NEW.id_compra
       FOR UPDATE OF c;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La compra % no existe', NEW.id_compra USING ERRCODE = 'P0002';
    END IF;
    IF NEW.origen = 'fondo' AND v_modo <> 'fondo' THEN
        RAISE EXCEPTION 'La compra #% se liquida con inversores: ningún pago sale del fondo',
            NEW.id_compra USING ERRCODE = '22023';
    END IF;
    IF NEW.origen = 'aporte' AND v_modo <> 'inversores' THEN
        RAISE EXCEPTION 'La compra #% se liquida con el fondo: no admite pagos con aportes',
            NEW.id_compra USING ERRCODE = '22023';
    END IF;
    RETURN NEW;
END;
$function$;

DROP VIEW IF EXISTS public.fdi_v_proveedor_credito;
DROP TRIGGER IF EXISTS trg_fdi_recepcion_cierre_credito ON public.fdi_dat_compra_recepcion;
DROP FUNCTION IF EXISTS public.fn_fdi_recepcion_cierre_credito();
DROP TRIGGER IF EXISTS trg_fdi_proveedor_credito_guardar ON public.fdi_dat_proveedor_credito;
DROP FUNCTION IF EXISTS public.fn_fdi_proveedor_credito_guardar();
DROP FUNCTION IF EXISTS public.fn_fdi_declarar_credito_proveedor(bigint);
DROP FUNCTION IF EXISTS public.fn_fdi_compra_usar_credito_proveedor(bigint, numeric);
DROP TABLE IF EXISTS public.fdi_dat_proveedor_credito;

ALTER TABLE public.fdi_dat_compra DROP COLUMN IF EXISTS cierre_credito;

ALTER TABLE public.fdi_dat_compra_pago
    DROP CONSTRAINT IF EXISTS fdi_dat_compra_pago_origen_check;
ALTER TABLE public.fdi_dat_compra_pago
    ADD CONSTRAINT fdi_dat_compra_pago_origen_check
    CHECK (origen IN ('fondo', 'aporte'));

ALTER TABLE public.fdi_dat_compra_pago
    DROP CONSTRAINT IF EXISTS fdi_pago_fuente_check;
ALTER TABLE public.fdi_dat_compra_pago
    ADD CONSTRAINT fdi_pago_fuente_check CHECK (
        (origen = 'fondo'
            AND id_cuenta IS NOT NULL
            AND id_medio_pago IS NOT NULL
            AND id_movimiento IS NOT NULL
            AND id_aporte IS NULL)
        OR (origen = 'aporte'
            AND id_aporte IS NOT NULL
            AND id_cuenta IS NULL
            AND id_medio_pago IS NULL
            AND id_movimiento IS NULL)
    );

DO $fin$
BEGIN
    IF position('wallet_proveedor' IN (
           SELECT pg_get_constraintdef(oid) FROM pg_constraint
            WHERE conname = 'fdi_pago_fuente_check')) > 0
       OR to_regclass('public.fdi_dat_proveedor_credito') IS NOT NULL
       OR to_regprocedure('public.fn_fdi_declarar_credito_proveedor(bigint)') IS NOT NULL THEN
        RAISE EXCEPTION 'El crédito del proveedor no se quitó del todo';
    END IF;
END;
$fin$;

COMMIT;
