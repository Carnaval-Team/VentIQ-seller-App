-- ============================================================================
-- 18_costo_real_en_recepcion.sql — el costo aterrizado ya existe en la
-- recepción, no recién al completarla
--
-- Entorno: aplicado en `newa` (2026-12-15). Es portable a main: normaliza
-- CRLF/LF (main guarda los cuerpos con CRLF) y salta si el parche ya está, así
-- que el pase puede reutilizarlo. Producción NO se toca por MCP: se entrega
-- como script del pase.
--
-- Problema medido (compra 113, recepción 378, 25.000 gasolina a 2,00):
--   · la línea de recepción guarda `precio_unitario` = 2,00 (factura) y el
--     adicional (5.000 de importadora) queda en `app_dat_recepcion_producto_costo`;
--   · `costo_real` (el unitario aterrizado, 2,20) solo lo escribía
--     `fn_actualizar_precio_promedio_recepcion_v2` AL COMPLETAR, así que una
--     recepción pendiente mostraba «2,00» y el adicional «aparecía después»;
--   · el reparto del adicional (`fn_fdi_compra_repartir_aterrizaje`) era una
--     segunda RPC del cliente: si fallaba o corría después de completar, nadie
--     recalculaba y el 2,20 se perdía;
--   · peor: reaterrizar un vínculo con cargo 0 **borraba** las filas que la
--     recepción había capturado por línea (medido: el 2,20 volvía a 2,00).
--
-- Qué hace:
--   1. `fn_fdi_recepcion_actualizar_costo_real(bigint)` — helper único:
--      `costo_real = precio_unitario + Σ monto_usd / cantidad` (D1: `monto_usd`
--      es el importe TOTAL de la línea). No toca `precio_promedio`: eso sigue
--      siendo del completar, que es cuando entra el stock.
--   2. `fn_fdi_compra_repartir_aterrizaje`:
--      · el concepto `Importadora` se exige solo si hay cargo (antes abortaba
--        el reparto de los ajustes en tiendas sin ese concepto y con cargo 0);
--      · `origen_pago` se valida solo si hay cargo (antes rechazaba el reparto
--        de ajustes con origen `wallet_proveedor`);
--      · si no hay nada que escribir, sale con `sin_cargo` **sin borrar nada**;
--      · el `DELETE` idempotente solo retira lo que esta función escribe
--        (`id_ajuste` o el cargo de importadora del vínculo);
--      · al terminar escribe `costo_real` de las líneas tocadas.
--   3. `fn_fdi_recepcion_con_costos` — escribe `costo_real` al crear la
--      recepción con sus costos adicionales.
--   4. `fn_fdi_compra_vincular_recepcion` — aterriza el cargo EN LA MISMA
--      llamada (deja de depender de una segunda RPC del cliente) y devuelve el
--      resultado en `aterrizaje`. Si el aterrizaje falla, el vínculo no se
--      pierde, pero el error viaja en la respuesta: nunca más en silencio.
--   5. `fn_fdi_compra_costo_resumen` — `cargo_importadora` sale de las filas
--      capitalizadas; antes solo miraba `monto_importadora` del vínculo y, con
--      el cargo metido como costo de la recepción, el «total aterrizado» de la
--      compra se quedaba en 50.000 mientras la línea decía 2,20/u (ahora 55.000).
--
-- No recalcula promedios históricos ni toca recepciones ya completadas.
--
-- ROLLBACK: 18_costo_real_en_recepcion_rollback.sql
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 0) Preflight
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v_falta text := '';
BEGIN
    IF to_regclass('public.app_dat_recepcion_productos') IS NULL THEN
        v_falta := v_falta || ' app_dat_recepcion_productos;';
    END IF;
    IF to_regclass('public.app_dat_recepcion_producto_costo') IS NULL THEN
        v_falta := v_falta || ' app_dat_recepcion_producto_costo;';
    END IF;
    IF to_regclass('public.fdi_dat_compra_recepcion') IS NULL THEN
        v_falta := v_falta || ' fdi_dat_compra_recepcion;';
    END IF;

    IF v_falta <> '' THEN
        RAISE EXCEPTION '18: faltan tablas:%.', v_falta USING ERRCODE = '42P01';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'app_dat_recepcion_productos'
           AND column_name = 'costo_real') THEN
        RAISE EXCEPTION '18: falta app_dat_recepcion_productos.costo_real';
    END IF;

    IF to_regprocedure('public.fn_fdi_compra_repartir_aterrizaje(bigint,numeric)') IS NULL THEN
        RAISE EXCEPTION '18: falta fn_fdi_compra_repartir_aterrizaje. Aplique 13b.'
            USING ERRCODE = 'P0002';
    END IF;
    IF to_regprocedure('public.fn_fdi_recepcion_con_costos(jsonb,jsonb,jsonb,uuid)') IS NULL THEN
        RAISE EXCEPTION '18: falta fn_fdi_recepcion_con_costos. Aplique el parche FDI.'
            USING ERRCODE = 'P0002';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text)') IS NULL THEN
        RAISE EXCEPTION '18: falta fn_fdi_compra_vincular_recepcion. Aplique 13a.'
            USING ERRCODE = 'P0002';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- 1) Helper: costo_real de una recepción = factura + adicionales / cantidad
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_recepcion_actualizar_costo_real(p_id_operacion bigint)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_tienda bigint;
    v_num    integer := 0;
BEGIN
    IF p_id_operacion IS NULL THEN
        RETURN 0;
    END IF;

    IF auth.uid() IS NOT NULL THEN
        SELECT o.id_tienda INTO v_tienda
          FROM public.app_dat_operaciones o
         WHERE o.id = p_id_operacion;
        IF v_tienda IS NULL
           OR NOT COALESCE(public.fn_user_can_access_tienda(v_tienda), false) THEN
            RAISE EXCEPTION '18: sin acceso a la operación %', p_id_operacion
                USING ERRCODE = '42501';
        END IF;
    END IF;

    WITH calc AS (
        SELECT rp.id,
               round(
                   COALESCE(rp.precio_unitario, 0)
                   + CASE WHEN COALESCE(rp.cantidad, 0) > 0
                          THEN COALESCE((
                                   SELECT sum(c.monto_usd)
                                     FROM public.app_dat_recepcion_producto_costo c
                                    WHERE c.id_recepcion_producto = rp.id
                                      AND c.revertido_at IS NULL), 0)
                               / rp.cantidad
                          ELSE 0 END
               , 6) AS costo
          FROM public.app_dat_recepcion_productos rp
         WHERE rp.id_operacion = p_id_operacion
    ), upd AS (
        UPDATE public.app_dat_recepcion_productos rp
           SET costo_real = calc.costo
          FROM calc
         WHERE rp.id = calc.id
           AND calc.costo > 0
           AND COALESCE(rp.costo_real, -1) IS DISTINCT FROM calc.costo
        RETURNING 1
    )
    SELECT count(*) INTO v_num FROM upd;

    RETURN COALESCE(v_num, 0);
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_recepcion_actualizar_costo_real(bigint) IS
  'costo_real de cada línea = precio_unitario + Σ costos adicionales (no revertidos) / cantidad. '
  'No toca precio_promedio: eso lo capitaliza fn_actualizar_precio_promedio_recepcion_v2 al completar.';

REVOKE ALL ON FUNCTION public.fn_fdi_recepcion_actualizar_costo_real(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_recepcion_actualizar_costo_real(bigint)
    TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2) Reparto del aterrizaje: no exigir lo que no se usa, no borrar ajeno y
--    escribir costo_real
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
BEGIN
    -- main guarda los cuerpos con CRLF y newa con LF: se normaliza antes de
    -- anclar para que el mismo script sirva en los dos entornos.
    d := replace(pg_get_functiondef('public.fn_fdi_compra_repartir_aterrizaje(bigint,numeric)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('omitido_por_vacio' in n) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    -- (a) `origen_pago` solo decide si el cargo capitaliza.
    IF position(E'    IF v_link.origen_pago NOT IN (''wallet_importadora'', ''externo'') THEN' in n) = 0 THEN
        RAISE EXCEPTION '18: ancla origen_pago no encontrada';
    END IF;
    n := replace(n, E'    IF v_link.origen_pago NOT IN (''wallet_importadora'', ''externo'') THEN', E'    IF COALESCE(v_link.monto_importadora, 0) > 0\n       AND v_link.origen_pago NOT IN (''wallet_importadora'', ''externo'') THEN');

    -- (b) El concepto Importadora solo hace falta cuando hay cargo.
    IF position(E'    IF v_id_tipo IS NULL THEN' in n) = 0 THEN
        RAISE EXCEPTION '18: ancla del concepto Importadora no encontrada';
    END IF;
    n := replace(n, E'    IF v_id_tipo IS NULL THEN\n        RAISE EXCEPTION ''13b: no hay tipo de costo Importadora (ni de la tienda % ni global).'', v_link.id_tienda\n            USING ERRCODE = ''P0002'';\n    END IF;\n', E'    -- El concepto Importadora solo se exige si de verdad hay cargo (abajo).\n');

    IF position(E'    v_cargo_usd := round(v_link.monto_importadora / v_tasa, 2);' in n) = 0 THEN
        RAISE EXCEPTION '18: ancla de v_cargo_usd no encontrada';
    END IF;
    n := replace(n, E'    v_cargo_usd := round(v_link.monto_importadora / v_tasa, 2);', E'    v_cargo_usd := round(v_link.monto_importadora / v_tasa, 2);\n\n    IF v_cargo_usd > 0 AND v_id_tipo IS NULL THEN\n        RAISE EXCEPTION ''13b: no hay tipo de costo Importadora (ni de la tienda % ni global).'', v_link.id_tienda\n            USING ERRCODE = ''P0002'';\n    END IF;');

    -- (c) Sin nada que escribir no se toca ninguna fila: antes este caso
    --     borraba los costos capturados por la recepción y el adicional se perdía.
    IF position(E'    DELETE FROM public.app_dat_recepcion_producto_costo c' in n) = 0 THEN
        RAISE EXCEPTION '18: ancla del DELETE no encontrada';
    END IF;
    n := replace(n, E'    DELETE FROM public.app_dat_recepcion_producto_costo c', E'    -- Nada que repartir: no se toca NINGUNA fila. Antes este caso borraba los\n    -- costos que la recepcion habia capturado por linea y el adicional se\n    -- perdia (medido: compra 113, el 2,20 volvia a 2,00 al reaterrizar).\n    IF v_cargo_usd = 0 AND NOT EXISTS (\n           SELECT 1 FROM public.fdi_dat_compra_ajuste a\n            WHERE a.id_compra = v_link.id_compra\n              AND a.afecta_inventario IS TRUE\n              AND a.monto_capitalizado > 0\n              AND a.id_tipo_costo IS NOT NULL) THEN\n        PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);\n        RETURN jsonb_build_object(''status'',''sin_cargo'',''capitaliza'',false,\n            ''id_compra_recepcion'',p_id_compra_recepcion,\n            ''id_compra'',v_link.id_compra,''id_operacion'',v_link.id_operacion,\n            ''origen_pago'',v_link.origen_pago,''tasa_usd'',v_tasa,\n            ''monto_importadora'',v_link.monto_importadora,\n            ''cargo_usd'',0,''ajustes_aplicados'',0,''omitido_por_vacio'',true);\n    END IF;\n\n    DELETE FROM public.app_dat_recepcion_producto_costo c');

    -- (d) El DELETE solo retira lo que esta función escribe.
    IF position(E'     WHERE c.id_compra_recepcion = p_id_compra_recepcion\n       AND c.revertido_at IS NULL;' in n) = 0 THEN
        RAISE EXCEPTION '18: ancla del WHERE del DELETE no encontrada';
    END IF;
    n := replace(n, E'     WHERE c.id_compra_recepcion = p_id_compra_recepcion\n       AND c.revertido_at IS NULL;', E'     WHERE c.id_compra_recepcion = p_id_compra_recepcion\n       AND c.revertido_at IS NULL\n       AND (c.id_ajuste IS NOT NULL OR (v_cargo_usd > 0 AND c.id_tipo_costo = v_id_tipo));');

    -- (e) La línea de recepción queda con el unitario aterrizado.
    IF position(E'    RETURN jsonb_build_object(' in n) = 0 THEN
        RAISE EXCEPTION '18: ancla del RETURN de repartir_aterrizaje no encontrada';
    END IF;
    n := replace(n, E'    RETURN jsonb_build_object(', E'    PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);\n\n    RETURN jsonb_build_object(');

    IF n = d THEN
        RAISE EXCEPTION '18: no se aplicó ningún cambio a fn_fdi_compra_repartir_aterrizaje';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 3) Recepción con costos: costo_real desde el alta
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    ancla text := E'    RETURN jsonb_build_object(\n        ''status'', ''success'',\n        ''id_operacion'', v_operacion,';
    nueva text := E'    -- El costo aterrizado existe ya en el alta, no solo al completar.\n    PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_operacion);\n\n    RETURN jsonb_build_object(\n        ''status'', ''success'',\n        ''id_operacion'', v_operacion,';
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_recepcion_con_costos(jsonb,jsonb,jsonb,uuid)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('fn_fdi_recepcion_actualizar_costo_real(v_operacion)' in n) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    IF position(ancla in n) = 0 THEN
        RAISE EXCEPTION '18: ancla del RETURN de fn_fdi_recepcion_con_costos no encontrada';
    END IF;
    IF (length(n) - length(replace(n, ancla, ''))) / length(ancla) <> 1 THEN
        RAISE EXCEPTION '18: el ancla del RETURN de fn_fdi_recepcion_con_costos no es única';
    END IF;

    n := replace(n, ancla, nueva);

    IF n = d THEN
        RAISE EXCEPTION '18: no se aplicó ningún cambio a fn_fdi_recepcion_con_costos';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 4) Vínculo compra↔recepción: aterriza en la misma llamada
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    ancla_decl text := E'    v_nuevo text; v_pct numeric := COALESCE(p_pct_importadora, 0);';
    ancla_ret  text := E'    RETURN jsonb_build_object(''status'',''ok'',''id_compra'',p_id_compra,';
    nuevo_ret  text := E'    -- El adicional de la compra se reparte AQUI, no en una segunda RPC del\n    -- cliente que podia fallar o llegar despues de completar. Un fallo no\n    -- deshace el vinculo, pero viaja en la respuesta: nunca en silencio.\n    BEGIN\n        v_aterrizaje := public.fn_fdi_compra_repartir_aterrizaje(v_link);\n    EXCEPTION WHEN OTHERS THEN\n        v_aterrizaje := jsonb_build_object(''status'', ''error'', ''message'', SQLERRM, ''sqlstate'', SQLSTATE, ''id_compra_recepcion'', v_link);\n    END;\n\n    RETURN jsonb_build_object(''status'',''ok'',''aterrizaje'',v_aterrizaje,''id_compra'',p_id_compra,';
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('v_aterrizaje jsonb;' in n) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    IF position(ancla_decl in n) = 0 OR position(ancla_ret in n) = 0 THEN
        RAISE EXCEPTION '18: anclas de fn_fdi_compra_vincular_recepcion no encontradas';
    END IF;
    IF (length(n) - length(replace(n, ancla_ret, ''))) / length(ancla_ret) <> 1 THEN
        RAISE EXCEPTION '18: el RETURN de fn_fdi_compra_vincular_recepcion no es único';
    END IF;

    n := replace(n, ancla_decl, ancla_decl || E'\n    v_aterrizaje jsonb;');
    n := replace(n, ancla_ret, nuevo_ret);

    IF n = d THEN
        RAISE EXCEPTION '18: no se aplicó ningún cambio a fn_fdi_compra_vincular_recepcion';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5) Resumen: el cargo que capitalizó cuenta aunque el vínculo diga 0
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
    n text;
    ancla_cargo text := E'           COALESCE(sum(r.monto_importadora), 0),';
    ancla_pct   text := E'    SELECT max(a.valor) INTO v_pct_decl';
    nuevo_cargo text := E'    -- Cargo de importadora real: lo capitalizado por concepto. El\n    -- monto_importadora del vinculo puede quedar en 0 cuando el cargo entro\n    -- como costo adicional de la recepcion, y entonces el total aterrizado de\n    -- la compra no lo contaba nadie.\n    SELECT COALESCE(sum(c.monto_usd), 0) INTO v_cargo\n      FROM public.app_dat_recepcion_producto_costo c\n      JOIN public.fdi_dat_compra_recepcion r ON r.id = c.id_compra_recepcion\n     WHERE r.id_compra = p_id_compra\n       AND c.id_ajuste IS NULL\n       AND c.revertido_at IS NULL;\n\n    IF v_cargo = 0 THEN\n        SELECT COALESCE(sum(r.monto_importadora), 0) INTO v_cargo\n          FROM public.fdi_dat_compra_recepcion r\n         WHERE r.id_compra = p_id_compra;\n    END IF;\n\n    SELECT max(a.valor) INTO v_pct_decl';
BEGIN
    d := replace(pg_get_functiondef('public.fn_fdi_compra_costo_resumen(bigint)'::regprocedure), E'\r\n', E'\n');
    n := d;

    IF position('INTO v_cargo' in n) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    IF position(ancla_cargo in n) = 0 OR position(ancla_pct in n) = 0 THEN
        RAISE EXCEPTION '18: anclas de fn_fdi_compra_costo_resumen no encontradas';
    END IF;

    n := replace(n, ancla_cargo, E'           0,');
    n := replace(n, ancla_pct, nuevo_cargo);

    IF n = d THEN
        RAISE EXCEPTION '18: no se aplicó ningún cambio a fn_fdi_compra_costo_resumen';
    END IF;

    EXECUTE n;
END;
$$;

-- ---------------------------------------------------------------------------
-- 6) Postflight
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v_rep text;
    v_rec text;
    v_vin text;
    v_res text;
BEGIN
    v_rep := pg_get_functiondef('public.fn_fdi_compra_repartir_aterrizaje(bigint,numeric)'::regprocedure);
    v_rec := pg_get_functiondef('public.fn_fdi_recepcion_con_costos(jsonb,jsonb,jsonb,uuid)'::regprocedure);
    v_vin := pg_get_functiondef('public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text)'::regprocedure);
    v_res := pg_get_functiondef('public.fn_fdi_compra_costo_resumen(bigint)'::regprocedure);

    IF position('fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion)' in v_rep) = 0 THEN
        RAISE EXCEPTION '18: repartir_aterrizaje no escribe costo_real';
    END IF;
    IF position('IF v_cargo_usd > 0 AND v_id_tipo IS NULL THEN' in v_rep) = 0 THEN
        RAISE EXCEPTION '18: repartir_aterrizaje sigue exigiendo Importadora sin cargo';
    END IF;
    IF position('IF COALESCE(v_link.monto_importadora, 0) > 0' in v_rep) = 0 THEN
        RAISE EXCEPTION '18: repartir_aterrizaje sigue validando origen_pago sin cargo';
    END IF;
    IF position('omitido_por_vacio' in v_rep) = 0 THEN
        RAISE EXCEPTION '18: repartir_aterrizaje sigue borrando filas sin nada que escribir';
    END IF;
    IF position('AND (c.id_ajuste IS NOT NULL OR (v_cargo_usd > 0 AND c.id_tipo_costo = v_id_tipo))' in v_rep) = 0 THEN
        RAISE EXCEPTION '18: el DELETE de repartir_aterrizaje no está acotado';
    END IF;
    IF position('fn_fdi_recepcion_actualizar_costo_real(v_operacion)' in v_rec) = 0 THEN
        RAISE EXCEPTION '18: fn_fdi_recepcion_con_costos no escribe costo_real';
    END IF;
    IF position('fn_fdi_compra_repartir_aterrizaje(v_link)' in v_vin) = 0 THEN
        RAISE EXCEPTION '18: el vínculo no aterriza en la misma llamada';
    END IF;
    IF position('''aterrizaje'',v_aterrizaje' in v_vin) = 0 THEN
        RAISE EXCEPTION '18: el vínculo no devuelve el resultado del aterrizaje';
    END IF;
    IF position('SELECT COALESCE(sum(c.monto_usd), 0) INTO v_cargo' in v_res) = 0 THEN
        RAISE EXCEPTION '18: costo_resumen sin cargo recalculado';
    END IF;
END;
$$;

COMMIT;
