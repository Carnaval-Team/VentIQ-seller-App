-- ============================================================================
-- fix_accesos_inventario_dueno.sql
--
-- `fn_listar_operaciones_inventario_new` armaba su CTE `accesos` a mano con
-- gerente, supervisor, auditor, almacenero y vendedor, pero **olvidaba
-- app_dat_dueno** (y superadmin). Un dueño que no también figura en
-- app_dat_gerente no veía ninguna operación en Inventario → Movimientos,
-- incluidas las de Apertura/Cierre de caja (tipos 16 y 17) y su detalle.
--
-- Arreglo centralizado: `fn_tiendas_accesibles_inventario()` es la única
-- fuente de tiendas visibles para el inventario. El CTE ya no repite la
-- lista, así que un rol nuevo o el dueño no se vuelven a quedar fuera.
--
-- Portable main/newa (normaliza CRLF→LF), idempotente y con rollback.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.fn_tiendas_accesibles_inventario()
RETURNS SETOF bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
    SELECT g.id_tienda FROM public.app_dat_gerente g WHERE g.uuid = auth.uid()
    UNION
    SELECT d.id_tienda FROM public.app_dat_dueno d WHERE d.uuid = auth.uid()
    UNION
    SELECT s.id_tienda FROM public.app_dat_supervisor s WHERE s.uuid = auth.uid()
    UNION
    SELECT a.id_tienda FROM public.auditor a WHERE a.uuid = auth.uid()
    UNION
    SELECT al.id_tienda
      FROM public.app_dat_almacenero am
      JOIN public.app_dat_almacen al ON al.id = am.id_almacen
     WHERE am.uuid = auth.uid()
       AND al.deleted_at IS NULL
    UNION
    SELECT tpv.id_tienda
      FROM public.app_dat_vendedor v
      JOIN public.app_dat_tpv tpv ON tpv.id = v.id_tpv
     WHERE v.uuid = auth.uid()
    UNION
    SELECT t.id
      FROM public.app_dat_tienda t
     WHERE EXISTS (
        SELECT 1 FROM public.app_dat_superadmin s
         WHERE s.uuid = auth.uid() AND s.activo = TRUE AND s.nivel_acceso = 1
     )
$function$;

REVOKE ALL ON FUNCTION public.fn_tiendas_accesibles_inventario() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_tiendas_accesibles_inventario() TO authenticated;

DO $$
DECLARE
    d text;
    n text;
    v_ini integer;
    v_fin integer;
BEGIN
    IF to_regprocedure('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)') IS NULL THEN
        RAISE EXCEPTION 'accesos inventario: falta fn_listar_operaciones_inventario_new';
    END IF;

    d := replace(
        pg_get_functiondef('public.fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure),
        E'\r\n', E'\n');

    IF position('fn_tiendas_accesibles_inventario()' in d) > 0 THEN
        RETURN; -- ya aplicado
    END IF;

    v_ini := position(E'    accesos AS (\n' in d);
    v_fin := position(E'\n    todas_ops AS (' in d);
    IF v_ini = 0 OR v_fin = 0 OR v_fin <= v_ini THEN
        RAISE EXCEPTION 'accesos inventario: no se encontro el CTE accesos';
    END IF;

    n := substring(d FROM 1 FOR v_ini - 1)
      || E'    accesos AS (\n        SELECT public.fn_tiendas_accesibles_inventario() AS id_tienda\n    ),\n\n'
      || substring(d FROM v_fin + 1);
    EXECUTE n;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;

-- Verificación de solo lectura (newa, tienda 44):
--   select p.proname, has_function_privilege('authenticated', p.oid, 'EXECUTE')
--     from pg_proc p where p.proname = 'fn_tiendas_accesibles_inventario';
--   select pg_get_functiondef('fn_listar_operaciones_inventario_new(bigint,bigint,bigint,smallint[],date,date,uuid,text,integer,integer,bigint,boolean,numeric)'::regprocedure)
--     like '%fn_tiendas_accesibles_inventario() AS id_tienda%';
-- En producción: un dueño (p. ej. churreria@inventtia.com) con el selector en
-- una tienda suya debe volver a ver Apertura/Cierre de caja en Movimientos.
