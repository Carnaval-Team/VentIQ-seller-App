-- ============================================================================
-- 20_ajustes_compra_financiados_rollback.sql — reversa de 20
--
-- Entorno: `newa`. Devuelve la regla anterior: en modo `inversores` el ajuste
-- nace `externo` y R8 vuelve a rechazar `fondo` en cualquier cargo.
--
-- Reversa por anclas e idempotente: si el parche ya no está, no hace nada.
-- main guarda los cuerpos con CRLF: se normaliza antes de anclar.
-- Los literales van con $q$ para no escapar comillas dentro de comillas.
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 1) R8: vuelve a rechazar `fondo` en todo cargo de una compra de inversores
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    con text := $q$    IF NEW.origen_pago = 'fondo' AND v_modo <> 'fondo' THEN
        IF TG_TABLE_NAME <> 'fdi_dat_compra_ajuste' THEN
            RAISE EXCEPTION 'La compra #% se liquida con aportes: ningún cargo lo paga el fondo (use wallet_importadora, wallet_proveedor o externo)',
                NEW.id_compra USING ERRCODE = '22023';
        END IF;
    END IF;$q$;
    sin text := $q$    IF NEW.origen_pago = 'fondo' AND v_modo <> 'fondo' THEN
        RAISE EXCEPTION 'La compra #% se liquida con aportes: ningún cargo lo paga el fondo (use wallet_importadora, wallet_proveedor o externo)',
            NEW.id_compra USING ERRCODE = '22023';
    END IF;$q$;
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_cargo_solo_fondo()'::regprocedure), E'\r\n', E'\n');
    n := d;
    IF position(con in n) = 0 THEN
        RETURN; -- ya revertido
    END IF;
    n := replace(n, con, sin);
    IF n = d THEN
        RAISE EXCEPTION 'rollback 20: R8 no se revirtió';
    END IF;
    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 2) Alta
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    con text := $q$                COALESCE((v_ajuste->>'afecta_inventario')::boolean, true),
                'fondo');$q$;
    sin text := $q$                COALESCE((v_ajuste->>'afecta_inventario')::boolean, true),
                CASE WHEN p_modo_liquidacion = 'inversores' THEN 'externo' ELSE 'fondo' END);$q$;
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid)'::regprocedure), E'\r\n', E'\n');
    n := d;
    IF position(con in n) = 0 THEN
        RETURN; -- ya revertido
    END IF;
    n := replace(n, con, sin);
    IF n = d THEN
        RAISE EXCEPTION 'rollback 20: fn_fdi_compra_crear no se revirtió';
    END IF;
    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 3) Edición
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    con text := $q$                COALESCE((v_ajuste->>'afecta_inventario')::boolean, true),
                'fondo');$q$;
    sin text := $q$                COALESCE((v_ajuste->>'afecta_inventario')::boolean, true),
                CASE WHEN v_c.modo_liquidacion = 'inversores' THEN 'externo' ELSE 'fondo' END);$q$;
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text)'::regprocedure), E'\r\n', E'\n');
    n := d;
    IF position(con in n) = 0 THEN
        RETURN; -- ya revertido
    END IF;
    n := replace(n, con, sin);
    IF n = d THEN
        RAISE EXCEPTION 'rollback 20: fn_fdi_compra_editar no se revirtió';
    END IF;
    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 4) Ajuste tardío
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    con text := $q$        v_monto, COALESCE(p_afecta_inventario, true), 'fondo',$q$;
    sin text := $q$        v_monto, COALESCE(p_afecta_inventario, true), CASE WHEN v_c.modo_liquidacion = 'inversores' THEN 'externo' ELSE 'fondo' END,$q$;
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_ajuste_agregar(bigint,bigint,text,numeric,text,boolean,uuid)'::regprocedure), E'\r\n', E'\n');
    n := d;
    IF position(con in n) = 0 THEN
        RETURN; -- ya revertido
    END IF;
    n := replace(n, con, sin);
    IF n = d THEN
        RAISE EXCEPTION 'rollback 20: fn_fdi_compra_ajuste_agregar no se revirtió';
    END IF;
    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5) Postflight
-- ---------------------------------------------------------------------------
DO $$
BEGIN
    IF position('TG_TABLE_NAME' in pg_get_functiondef('public.fn_fdi_cargo_solo_fondo()'::regprocedure)) > 0 THEN
        RAISE EXCEPTION 'rollback 20: R8 sigue relajado para los ajustes';
    END IF;
END;
$$;

COMMIT;
