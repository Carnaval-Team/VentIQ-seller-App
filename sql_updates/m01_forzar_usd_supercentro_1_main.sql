-- ============================================================================
-- m01_forzar_usd_supercentro_1_main.sql
--
-- Deja la tienda 243 (Supercentro 1) en modalidad "Forzar moneda de venta USD":
--   permitir_moneda_por_producto = false
--   forzar_moneda_venta = true
--   moneda_venta_forzada = 'USD'
--
-- Notas:
--   - No retira los CHECK de la politica ni activa "Moneda por producto". Con
--     el flag en false, los CHECK m01_politica_flag_apagada /
--     m01_politica_revision_flag_apagada se cumplen y la revision se publica.
--   - Si mas adelante se quiere "Moneda por producto", hay que retirar ambos
--     CHECK (como hace m01_r25_activar_flag_tienda_propuesta.sql) y activar el
--     flag por la RPC; no se puede convivir con la moneda forzada.
--   - Este script deja el flag en false aunque estuviera en true: la GUC
--     app.m01_politica_flag_autorizada solo autoriza ese cambio de flag.
--
-- Aplicar como postgres en el SQL Editor de Supabase. Es idempotente: si la
-- configuracion ya coincide, el trigger no inserta una revision duplicada.
-- ============================================================================

BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
DECLARE
    v_nombre text;
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';
    END IF;
    IF to_regclass('public.app_dat_configuracion_tienda') IS NULL
       OR to_regclass('public.app_dat_politica_moneda_revision') IS NULL
       OR to_regclass('public.app_dat_tienda_moneda') IS NULL THEN
        RAISE EXCEPTION 'Faltan tablas de configuracion/politica; revisar estado M01';
    END IF;
    IF to_regprocedure('public.fn_m01_politica_insertar_revision(bigint)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_m01_politica_insertar_revision(bigint); no publicar la revision';
    END IF;

    SELECT t.denominacion INTO v_nombre
    FROM public.app_dat_tienda t
    WHERE t.id = 243;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No existe la tienda 243';
    END IF;
    IF v_nombre IS DISTINCT FROM 'Supercentro 1' THEN
        RAISE EXCEPTION 'La tienda 243 se llama "%" y no "Supercentro 1"; abortado', v_nombre;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.app_dat_configuracion_tienda c WHERE c.id_tienda = 243
    ) THEN
        RAISE EXCEPTION 'No existe configuracion de tienda para 243';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM public.app_dat_tienda_moneda m
        WHERE m.id_tienda = 243
          AND m.moneda = 'USD'
          AND m.activo IS TRUE
    ) THEN
        RAISE EXCEPTION 'La tienda 243 no tiene USD activo; no se puede forzar USD';
    END IF;
END;
$preflight$;

-- Autoriza el cambio de flag si la tienda venia con "Moneda por producto"
-- activa; la misma pasada lo apaga y enciende la moneda forzada.
SELECT set_config('app.m01_politica_flag_autorizada', 'yes', true);

UPDATE public.app_dat_configuracion_tienda
SET permitir_moneda_por_producto = false,
    forzar_moneda_venta = true,
    moneda_venta_forzada = 'USD'
WHERE id_tienda = 243;

DO $verify$
DECLARE
    v_flag boolean;
    v_forzar boolean;
    v_forzada text;
    v_rev_id bigint;
    v_rev_flag boolean;
    v_rev_forzar boolean;
    v_rev_forzada text;
    v_rev_monedas jsonb;
BEGIN
    SELECT c.permitir_moneda_por_producto,
           c.forzar_moneda_venta,
           c.moneda_venta_forzada
      INTO v_flag, v_forzar, v_forzada
    FROM public.app_dat_configuracion_tienda c
    WHERE c.id_tienda = 243;
    IF v_flag IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'La tienda 243 no quedo con permitir_moneda_por_producto=false';
    END IF;
    IF v_forzar IS DISTINCT FROM true OR v_forzada IS DISTINCT FROM 'USD' THEN
        RAISE EXCEPTION 'La tienda 243 no quedo forzando USD (forzar=%, moneda=%)',
            v_forzar, v_forzada;
    END IF;

    SELECT r.id,
           r.permitir_moneda_por_producto,
           r.forzar_moneda_venta,
           r.moneda_venta_forzada,
           r.monedas_habilitadas
      INTO v_rev_id, v_rev_flag, v_rev_forzar, v_rev_forzada, v_rev_monedas
    FROM public.app_dat_politica_moneda_revision r
    WHERE r.id_tienda = 243
    ORDER BY r.numero DESC
    LIMIT 1;
    IF v_rev_id IS NULL
       OR v_rev_flag IS DISTINCT FROM false
       OR v_rev_forzar IS DISTINCT FROM true
       OR v_rev_forzada IS DISTINCT FROM 'USD' THEN
        RAISE EXCEPTION 'La revision de politica de la tienda 243 no refleja el forzado de USD';
    END IF;
    IF v_rev_monedas IS DISTINCT FROM (
        SELECT COALESCE(
            jsonb_agg(btrim(m.moneda::text) ORDER BY m.orden, m.moneda),
            '[]'::jsonb
        )
        FROM public.app_dat_tienda_moneda m
        WHERE m.id_tienda = 243 AND m.activo IS TRUE
    ) THEN
        RAISE EXCEPTION 'La revision de politica no coincide con las monedas activas de la tienda 243';
    END IF;

    RAISE NOTICE 'OK: tienda 243 forzando USD; revision % publicada', v_rev_id;
END;
$verify$;

COMMIT;

-- Comprobacion posterior (solo lectura).
SELECT c.id_tienda,
       t.denominacion,
       c.permitir_moneda_por_producto,
       c.forzar_moneda_venta,
       c.moneda_venta_forzada,
       r.id AS id_revision,
       r.numero,
       r.permitir_moneda_por_producto AS revision_flag,
       r.forzar_moneda_venta AS revision_forzar,
       r.moneda_venta_forzada AS revision_forzada,
       r.monedas_habilitadas
FROM public.app_dat_configuracion_tienda c
JOIN public.app_dat_tienda t ON t.id = c.id_tienda
LEFT JOIN LATERAL (
    SELECT rr.*
    FROM public.app_dat_politica_moneda_revision rr
    WHERE rr.id_tienda = c.id_tienda
    ORDER BY rr.numero DESC
    LIMIT 1
) r ON true
WHERE c.id_tienda = 243;
