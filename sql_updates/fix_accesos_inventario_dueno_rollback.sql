-- Rollback de fix_accesos_inventario_dueno.sql.
-- Restaura el CTE accesos original (sin dueño) y quita el helper.

BEGIN;

DO $$
DECLARE
    d text;
    n text;
    patched text := E'    accesos AS (\n        SELECT public.fn_tiendas_accesibles_inventario() AS id_tienda\n    ),\n\n';
    original text := E'    accesos AS (\n        SELECT g.id_tienda  FROM app_dat_gerente    g   WHERE g.uuid  = auth.uid()\n        UNION\n        SELECT s.id_tienda  FROM app_dat_supervisor  s   WHERE s.uuid  = auth.uid()\n        UNION\n        SELECT aud.id_tienda FROM auditor            aud WHERE aud.uuid = auth.uid()\n        UNION\n        SELECT a.id_tienda  FROM app_dat_almacenero  al\n                             JOIN app_dat_almacen    a  ON al.id_almacen = a.id\n                             WHERE al.uuid = auth.uid()\n        UNION\n        SELECT tpv.id_tienda FROM app_dat_vendedor   v\n                              JOIN app_dat_tpv       tpv ON v.id_tpv = tpv.id\n                              WHERE v.uuid = auth.uid()\n    ),\n\n';
BEGIN
    d := replace(
        pg_get_functiondef('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure),
        E'\r\n', E'\n');
    IF position('fn_tiendas_accesibles_inventario()' in d) = 0 THEN
        RETURN; -- no hay parche que revertir
    END IF;
    n := replace(d, patched, original);
    IF n = d THEN
        RAISE EXCEPTION 'rollback accesos inventario: no se encontro el CTE parcheado';
    END IF;
    EXECUTE n;
END;
$$;

DROP FUNCTION IF EXISTS public.fn_tiendas_accesibles_inventario();

NOTIFY pgrst, 'reload schema';

COMMIT;
