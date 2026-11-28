-- ============================================================================
-- fix_fdi_reparto_ganancia_retirada_cero.sql
--
-- Arregla un bloqueo real de `fn_fdi_repartir_ganancia` (R7), encontrado al
-- implementar la liquidación por isotanque (`docs/planes/combustibles/PLAN.md`,
-- decisión D7).
--
-- SÍNTOMA
--   Una liquidación cuyo detalle solo deposita al fondo (`monto_ganancia_retirada
--   = 0`) fallaba igualmente por dos validaciones que no aplican cuando no se
--   reparte nada:
--     · `Solo el dueño puede liquidar ganancias` (42501)
--     · `La participación de los inversores activos debe sumar 100%`
--   Consecuencia medida: tienda 4 tiene 3 inversores que suman 99,99 %, así que
--   ni el dueño podía liquidar sin retirada. Afecta igual a la liquidación
--   global, no solo a la de combustibles.
--
-- CAUSA
--   La salida temprana `IF NEW.monto_ganancia_retirada = 0 THEN RETURN NEW;`
--   estaba DESPUÉS de la comprobación de dueño y de la suma de porcentajes
--   (`compra/01_motor_dinero.sql:243-252`).
--
-- ARREGLO
--   La salida temprana pasa a estar justo después de «sin inversores activos».
--   No se relaja ninguna validación para retirada > 0: dueño, suma 100 %,
--   dos decimales y reparto quedan idénticos.
--
-- Idempotente. Rollback: fix_fdi_reparto_ganancia_retirada_cero_rollback.sql
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_fdi_repartir_ganancia() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_tienda    bigint;
    v_igual     boolean;
    v_total     numeric;
    v_n         integer;
    v_asignado  numeric := 0;
    v_monto     numeric;
    v_pct       numeric;
    v_i         record;
    v_ultimo    bigint;
BEGIN
    SELECT id_tienda, repartir_igual INTO STRICT v_tienda, v_igual
    FROM public.fdi_dat_liquidacion WHERE id = NEW.id_liquidacion;

    SELECT sum(porcentaje), max(id), count(*)
      INTO v_total, v_ultimo, v_n
    FROM public.fdi_dat_inversor
    WHERE id_tienda = v_tienda AND activo;

    -- Sin inversores activos no hay reparto: la liquidación sigue siendo válida.
    IF v_n IS NULL OR v_n = 0 THEN
        RETURN NEW;
    END IF;

    -- Sin ganancia retirada no hay nada que repartir ni que validar.
    -- Esta salida va ANTES de exigir dueño y de exigir que los porcentajes
    -- sumen 100: esos requisitos solo tienen sentido si se reparte dinero.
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
        -- En reparto por % el último cierra la suma; en reparto igual el
        -- remanente queda en el fondo.
        v_monto := CASE WHEN NOT v_igual AND v_i.id = v_ultimo
                        THEN NEW.monto_ganancia_retirada - v_asignado
                        ELSE trunc(NEW.monto_ganancia_retirada * v_pct / 100, 2) END;
        INSERT INTO public.fdi_dat_inversor_reparto
            (id_tienda, id_inversor, id_detalle, nombre_snapshot, porcentaje_snapshot, moneda, monto)
        VALUES
            (v_tienda, v_i.id, NEW.id, v_i.nombre, v_pct, NEW.moneda, v_monto);
        v_asignado := v_asignado + v_monto;
    END LOOP;
    RETURN NEW;
END;
$$;

-- Verificación interna: la salida temprana debe quedar antes de dueño y suma.
DO $$
DECLARE
    d text := pg_get_functiondef('public.fn_fdi_repartir_ganancia'::regproc);
    p_cero  integer := position('monto_ganancia_retirada = 0' in d);
    p_dueno integer := position('Solo el dueño puede liquidar' in d);
    p_suma  integer := position('debe sumar 100' in d);
BEGIN
    IF p_cero = 0 OR p_dueno = 0 OR p_suma = 0 THEN
        RAISE EXCEPTION 'No se reconoce el cuerpo de fn_fdi_repartir_ganancia';
    END IF;
    IF NOT (p_cero < p_dueno AND p_cero < p_suma) THEN
        RAISE EXCEPTION 'La salida por retirada 0 sigue después de las validaciones (cero=%, dueño=%, suma=%)',
            p_cero, p_dueno, p_suma;
    END IF;
END;
$$;

COMMIT;