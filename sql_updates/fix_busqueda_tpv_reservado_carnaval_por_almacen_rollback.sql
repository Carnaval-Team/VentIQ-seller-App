-- ============================================================================
-- fix_busqueda_tpv_reservado_carnaval_por_almacen_rollback.sql
--
-- Rollback de fix_busqueda_tpv_reservado_carnaval_por_almacen.sql.
-- Quita el JOIN de app_dat_layout_almacen que acota reservado_carnaval al
-- almacen del TPV en get_productos_by_categoria_tpv_search_meta_v4 y _v3.
-- Misma estrategia: cuerpo vivo, CRLF normalizado, ancla exacta e idempotente.
-- ============================================================================

BEGIN;

DO $rollback_reserva_carnaval_almacen$
DECLARE
    firmas regprocedure[] := ARRAY[
        'public.get_productos_by_categoria_tpv_search_meta_v4(bigint,bigint,bigint,text,boolean)'::regprocedure,
        'public.get_productos_by_categoria_tpv_search_meta_v3(bigint,bigint,bigint,text,boolean)'::regprocedure
    ];
    firma regprocedure;
    d text;
    n text;
    insercion constant text := E'\n' || 'JOIN public.app_dat_layout_almacen la_carnaval ON la_carnaval.id = rpc.id_ubicacion AND la_carnaval.id_almacen = v_id_almacen';
    v_anclas integer;
BEGIN
    FOREACH firma IN ARRAY firmas LOOP
        d := replace(pg_get_functiondef(firma), E'\r\n', E'\n');

        IF position('la_carnaval.id_almacen = v_id_almacen' in d) = 0 THEN
            CONTINUE; -- no hay parche que revertir
        END IF;

        v_anclas := (length(d) - length(replace(d, insercion, ''))) / length(insercion);
        IF v_anclas <> 1 THEN
            RAISE EXCEPTION 'rollback reserva carnaval: % tiene el join acotado % veces (se esperaba 1)', firma, v_anclas;
        END IF;

        n := replace(d, insercion, '');
        EXECUTE n;
    END LOOP;
END;
$rollback_reserva_carnaval_almacen$;

NOTIFY pgrst, 'reload schema';

COMMIT;
