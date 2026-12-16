-- ============================================================================
-- fix_18_repartir_perform_duplicado.sql — limpia el PERFORM repetido que dejó
-- el parche 18 al aplicarse dos veces sobre la guarda de `repartir_aterrizaje`
--
-- Síntoma: `fn_fdi_compra_repartir_aterrizaje` llama DOS veces seguidas a
-- `fn_fdi_recepcion_actualizar_costo_real` en la salida temprana `sin_cargo`.
-- Es inocuo (el helper es idempotente), pero es trabajo duplicado y confunde.
--
-- Medido el 2026-12-16: main lo tiene (3 llamadas: 2 en la guarda + 1 al
-- final); newa no (2 llamadas), así que allí este script no hace nada.
--
-- Idempotente y CRLF-safe (main guarda los cuerpos con CRLF). No toca datos.
-- ============================================================================

DO $$
DECLARE
    d text;
    n text;
    doble text := E'        PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);\n        PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);\n';
    simple text := E'        PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);\n';
BEGIN
    d := replace(
        pg_get_functiondef('public.fn_fdi_compra_repartir_aterrizaje(bigint,numeric)'::regprocedure),
        E'\r\n', E'\n');
    n := d;

    IF position(doble in n) = 0 THEN
        RETURN; -- no está duplicado: nada que hacer
    END IF;

    n := replace(n, doble, simple);

    IF n = d THEN
        RAISE EXCEPTION 'fix_18: el PERFORM estaba duplicado pero no se reemplazó';
    END IF;

    EXECUTE n;
END;
$$;

DO $$
DECLARE
    v text;
BEGIN
    v := pg_get_functiondef('public.fn_fdi_compra_repartir_aterrizaje(bigint,numeric)'::regprocedure);
    IF (length(v) - length(replace(v, 'PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);', '')))
       / length('PERFORM public.fn_fdi_recepcion_actualizar_costo_real(v_link.id_operacion);') > 2 THEN
        RAISE EXCEPTION 'fix_18: sigue habiendo más de 2 llamadas al helper';
    END IF;
END;
$$;
