-- =============================================================================
-- 19 · Reparto de la ganancia en enteros (L12)
-- =============================================================================
-- `compra/01_motor_dinero.sql` reescribió el trigger con trunc(…, 2) y, en el
-- reparto por %, el último inversor absorbía la diferencia. La pantalla y
-- `fn_fdi_crear_liquidacion` (04) asumen enteros: cada inversor recibe su
-- parte truncada a unidades y la diferencia queda en
-- fdi_dat_inversor_reparto.remanente del inversor de mayor %, que se paga con
-- su reparto (fdi_v_pendiente_pagar).
--
-- Mismo cuerpo que newa al 2026-12-22 (incluye la salida por retirada 0 de
-- `sql_updates/fix_fdi_reparto_ganancia_retirada_cero.sql`); solo cambia el
-- cálculo de v_monto. Idempotente.
-- =============================================================================

CREATE OR REPLACE FUNCTION public.fn_fdi_repartir_ganancia()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_tienda    bigint;
    v_igual     boolean;
    v_total     numeric;
    v_n         integer;
    v_monto     numeric;
    v_pct       numeric;
    v_i         record;
BEGIN
    SELECT id_tienda, repartir_igual INTO STRICT v_tienda, v_igual
    FROM public.fdi_dat_liquidacion WHERE id = NEW.id_liquidacion;

    SELECT sum(porcentaje), count(*)
      INTO v_total, v_n
    FROM public.fdi_dat_inversor
    WHERE id_tienda = v_tienda AND activo;

    IF v_n IS NULL OR v_n = 0 THEN
        RETURN NEW;
    END IF;

    IF NEW.monto_ganancia_retirada = 0 THEN RETURN NEW; END IF;

    IF NOT COALESCE(public.fn_user_is_dueno(v_tienda), false) THEN
        RAISE EXCEPTION 'Solo el dueño puede liquidar ganancias' USING ERRCODE = '42501';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('fdi_inversores:' || v_tienda, 0));

    IF NOT v_igual AND v_total IS DISTINCT FROM 100::numeric THEN
        RAISE EXCEPTION 'La participación de los inversores activos debe sumar 100%%';
    END IF;
    IF NEW.monto_ganancia_retirada <> round(NEW.monto_ganancia_retirada, 2) THEN
        RAISE EXCEPTION 'La ganancia retirada debe tener como máximo dos decimales';
    END IF;

    FOR v_i IN SELECT * FROM public.fdi_dat_inversor
                WHERE id_tienda = v_tienda AND activo ORDER BY id LOOP
        v_pct := CASE WHEN v_igual THEN 100.0 / v_n ELSE v_i.porcentaje END;
        -- Enteros en los dos modos; nadie absorbe la diferencia aquí:
        -- fn_fdi_crear_liquidacion la guarda como remanente.
        v_monto := CASE WHEN v_igual
                        THEN trunc(NEW.monto_ganancia_retirada / v_n)
                        ELSE trunc(NEW.monto_ganancia_retirada * v_i.porcentaje / 100) END;
        INSERT INTO public.fdi_dat_inversor_reparto
            (id_tienda, id_inversor, id_detalle, nombre_snapshot, porcentaje_snapshot, moneda, monto)
        VALUES
            (v_tienda, v_i.id, NEW.id, v_i.nombre, v_pct, NEW.moneda, v_monto);
    END LOOP;
    RETURN NEW;
END;
$function$;
