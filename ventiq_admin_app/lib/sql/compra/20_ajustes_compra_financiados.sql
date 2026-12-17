-- ============================================================================
-- 20_ajustes_compra_financiados.sql — los costos adicionales de una compra se
-- financian con la fuente de la compra, también en modo inversores
--
-- Entorno: aplicado en `newa` (2026-12-17). Portable e idempotente (normaliza
-- CRLF/LF y salta si ya está). Producción NO se toca por MCP: va en el pase.
--
-- Decisión del dueño (2026-12-17): el adicional de una compra (seguro, flete,
-- aduana) forma parte de lo que hay que cubrir. Antes se guardaba con
-- `origen_pago = 'externo'` cuando el modo era `inversores`, y como
-- `fn_fdi_compra_recalcular` sólo suma a `total_financiado` los ajustes con
-- origen `fondo`, esos importes NO se financiaban: los inversores cubrían
-- 50.000 y la liquidación les descontaba un costo de 55.000 (medido en la
-- compra 115 de Yoe Store: Seguro 5.000, aportes 50.000).
--
-- Regla nueva: `origen_pago = 'fondo'` significa «lo financia la fuente de la
-- compra» — el fondo en modo `fondo`, los aportes en modo `inversores`.
--   · `fn_fdi_compra_crear` / `fn_fdi_compra_editar`: el ajuste nace `fondo`.
--   · `fn_fdi_compra_ajuste_agregar` (06d, parcheado por 07): también `fondo`.
--   · `fn_fdi_cargo_solo_fondo` (R8): deja de rechazar `fondo` en los AJUSTES de
--     una compra de inversores; el cargo de la RECEPCIÓN sigue sin admitirlo.
--
-- No toca `total_financiado` de compras ya pagadas: eso lo repara 21.
--
-- ROLLBACK: 20_ajustes_compra_financiados_rollback.sql
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 0) Preflight
-- ---------------------------------------------------------------------------
DO $$
BEGIN
    IF to_regprocedure('public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid)') IS NULL THEN
        RAISE EXCEPTION '20: falta fn_fdi_compra_crear. Aplique 12.' USING ERRCODE = 'P0002';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text)') IS NULL THEN
        RAISE EXCEPTION '20: falta fn_fdi_compra_editar. Aplique 12.' USING ERRCODE = 'P0002';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_ajuste_agregar(bigint,bigint,text,numeric,text,boolean,uuid)') IS NULL THEN
        RAISE EXCEPTION '20: falta fn_fdi_compra_ajuste_agregar. Aplique 06d y 07.' USING ERRCODE = 'P0002';
    END IF;
    IF to_regprocedure('public.fn_fdi_cargo_solo_fondo()') IS NULL THEN
        RAISE EXCEPTION '20: falta fn_fdi_cargo_solo_fondo. Aplique 07.' USING ERRCODE = 'P0002';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- 1) R8: el ajuste de una compra de inversores sí lo financian los aportes
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    ancla text := E'    IF NEW.origen_pago = ''fondo'' AND v_modo <> ''fondo'' THEN\n        RAISE EXCEPTION ''La compra #% se liquida con aportes: ningún cargo lo paga el fondo (use wallet_importadora, wallet_proveedor o externo)'',\n            NEW.id_compra USING ERRCODE = ''22023'';\n    END IF;';
    nuevo text := E'    IF NEW.origen_pago = ''fondo'' AND v_modo <> ''fondo'' THEN\n        -- Decisión 2026-12-17: en una compra de inversores, el AJUSTE de la\n        -- compra se financia con los aportes (origen ''fondo'' = «lo financia la\n        -- fuente de la compra»). El cargo de la RECEPCIÓN sigue sin admitirlo.\n        IF TG_TABLE_NAME <> ''fdi_dat_compra_ajuste'' THEN\n            RAISE EXCEPTION ''La compra #% se liquida con aportes: ningún cargo lo paga el fondo (use wallet_importadora, wallet_proveedor o externo)'',\n                NEW.id_compra USING ERRCODE = ''22023'';\n        END IF;\n    END IF;';
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_cargo_solo_fondo()'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('TG_TABLE_NAME <> ''fdi_dat_compra_ajuste''' in n) > 0 THEN
        RETURN; -- ya aplicado
    END IF;
    IF position(ancla in n) = 0 THEN
        RAISE EXCEPTION '20: ancla del bloque R8 no encontrada';
    END IF;

    n := replace(n, ancla, nuevo);
    IF n = d THEN
        RAISE EXCEPTION '20: R8 sin cambios';
    END IF;
    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2) Alta y edición: el ajuste nace financiado
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    ancla text := E'CASE WHEN p_modo_liquidacion = ''inversores'' THEN ''externo'' ELSE ''fondo'' END';
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid)'::regprocedure), E'\r\n', E'\n');
    n := d;
    IF position(ancla in n) = 0 THEN
        RETURN; -- ya aplicado
    END IF;
    n := replace(n, ancla, '''fondo''');
    EXECUTE n;
END;
$$;

DO $$
DECLARE
    d text;
    n text;
    ancla text := E'CASE WHEN v_c.modo_liquidacion = ''inversores'' THEN ''externo'' ELSE ''fondo'' END';
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text)'::regprocedure), E'\r\n', E'\n');
    n := d;
    IF position(ancla in n) = 0 THEN
        RETURN; -- ya aplicado
    END IF;
    n := replace(n, ancla, '''fondo''');
    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 3) Ajuste tardío (06d): también financiado en inversores
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    ancla text := E'CASE WHEN v_c.modo_liquidacion = ''inversores'' THEN ''externo'' ELSE ''fondo'' END';
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_ajuste_agregar(bigint,bigint,text,numeric,text,boolean,uuid)'::regprocedure), E'\r\n', E'\n');
    n := d;
    IF position(ancla in n) = 0 THEN
        RETURN; -- ya aplicado
    END IF;
    n := replace(n, ancla, '''fondo''');
    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 4) Postflight
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v_r8 text;
    v_cre text;
    v_edi text;
    v_agr text;
BEGIN
    v_r8  := pg_get_functiondef('public.fn_fdi_cargo_solo_fondo()'::regprocedure);
    v_cre := pg_get_functiondef('public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid)'::regprocedure);
    v_edi := pg_get_functiondef('public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text)'::regprocedure);
    v_agr := pg_get_functiondef('public.fn_fdi_compra_ajuste_agregar(bigint,bigint,text,numeric,text,boolean,uuid)'::regprocedure);

    IF position('TG_TABLE_NAME <> ''fdi_dat_compra_ajuste''' in v_r8) = 0 THEN
        RAISE EXCEPTION '20: R8 no quedó relajado para los ajustes';
    END IF;
    IF position(E'''inversores'' THEN ''externo''' in v_cre) > 0
       OR position(E'''inversores'' THEN ''externo''' in v_edi) > 0
       OR position(E'''inversores'' THEN ''externo''' in v_agr) > 0 THEN
        RAISE EXCEPTION '20: alguna función sigue derivando externo para inversores';
    END IF;
END;
$$;

COMMIT;
