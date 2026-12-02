-- ============================================================================
-- M01 FASE 3 PASO D — policies de app_dat_tienda / app_dat_operaciones y
--  RLS + revocacion total de app_dat_operacion_offline_idempotencia.
--  Es el paso de mayor superficie: cualquier lectura/escritura directa de
--  operaciones fuera del alcance de tienda queda denegada.
-- ============================================================================
BEGIN;

SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';
    END IF;
    IF has_schema_privilege('anon', 'public', 'CREATE')
       OR has_schema_privilege('authenticated', 'public', 'CREATE') THEN
        RAISE EXCEPTION 'public permite CREATE a roles no confiables; revisar antes de aplicar';
    END IF;
END;
$preflight$;

-- ============================================================================
-- Fuente: m01_r0e_operaciones_tienda_idempotencia_propuesta.sql
-- ============================================================================

-- Operar != leer: admin o vendedor/almacenero/jefe de la tienda.


GRANT EXECUTE ON FUNCTION public.fn_m01_operaciones_puede_operar(bigint) TO authenticated;


-- =====================================================
-- app_dat_tienda
-- =====================================================

DROP POLICY "tienda policy" ON public.app_dat_tienda;


CREATE POLICY m01_tienda_leer ON public.app_dat_tienda
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id));


CREATE POLICY m01_tienda_actualizar ON public.app_dat_tienda
    FOR UPDATE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id))
    WITH CHECK (public.fn_config_tienda_puede_escribir(id));


REVOKE ALL ON TABLE public.app_dat_tienda FROM anon;


-- =====================================================
-- app_dat_operaciones
-- =====================================================

DROP POLICY "Open access to operaciones" ON public.app_dat_operaciones;

DROP POLICY "operaciones permitidas" ON public.app_dat_operaciones;


CREATE POLICY m01_operaciones_leer ON public.app_dat_operaciones
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id_tienda));


CREATE POLICY m01_operaciones_insertar ON public.app_dat_operaciones
    FOR INSERT TO authenticated
    WITH CHECK (public.fn_m01_operaciones_puede_operar(id_tienda));


CREATE POLICY m01_operaciones_actualizar ON public.app_dat_operaciones
    FOR UPDATE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda))
    WITH CHECK (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY m01_operaciones_eliminar ON public.app_dat_operaciones
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


REVOKE ALL ON TABLE public.app_dat_operaciones FROM anon;


-- =====================================================
-- app_dat_operacion_offline_idempotencia (RLS estaba desactivado)
-- =====================================================

ALTER TABLE public.app_dat_operacion_offline_idempotencia ENABLE ROW LEVEL SECURITY;


CREATE POLICY m01_idempotencia_leer ON public.app_dat_operacion_offline_idempotencia
    FOR SELECT TO authenticated
    USING (uuid_usuario = auth.uid());


REVOKE ALL ON TABLE public.app_dat_operacion_offline_idempotencia FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.app_dat_operacion_offline_idempotencia TO authenticated;


-- REVOKE ALL ON TABLE no retira GRANTs hechos por columna ni los de PUBLIC:
-- se revocan explicitamente todas las columnas existentes.
DO $idempotencia_cols$
DECLARE
    v_cols text;
BEGIN
    SELECT string_agg(format('%I', attname), ', ' ORDER BY attnum)
      INTO v_cols
      FROM pg_attribute
     WHERE attrelid = 'public.app_dat_operacion_offline_idempotencia'::regclass
       AND attnum > 0
       AND NOT attisdropped;
    IF v_cols IS NOT NULL THEN
        EXECUTE format(
            'REVOKE ALL (%s) ON TABLE public.app_dat_operacion_offline_idempotencia FROM PUBLIC, anon, authenticated',
            v_cols
        );
    END IF;
END;
$idempotencia_cols$;


-- Verificacion: tras los revokes no debe quedar escritura efectiva
-- (tabular ni por columna) para los roles de cliente.
DO $idempotencia_verify$
BEGIN
    IF has_table_privilege('anon', 'public.app_dat_operacion_offline_idempotencia', 'SELECT')
       OR has_any_column_privilege('anon', 'public.app_dat_operacion_offline_idempotencia', 'SELECT')
       OR has_any_column_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'INSERT')
       OR has_any_column_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'UPDATE')
       OR has_table_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'DELETE')
       OR has_table_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'TRUNCATE')
       OR has_table_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'TRIGGER') THEN
        RAISE EXCEPTION 'app_dat_operacion_offline_idempotencia conserva privilegios indebidos para anon/authenticated';
    END IF;
END;
$idempotencia_verify$;

-- ============================================================================
-- Fuente: m01_r0e2_idempotencia_revokes_propuesta.sql
-- ============================================================================

-- 1) Nivel tabla: tambien PUBLIC (de donde heredan anon y authenticated).
REVOKE ALL ON TABLE public.app_dat_operacion_offline_idempotencia FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.app_dat_operacion_offline_idempotencia TO authenticated;


-- 2) Nivel columna: REVOKE ALL ON TABLE no cubre GRANTs por columna.
DO $idempotencia_cols$
DECLARE
    v_cols text;
BEGIN
    SELECT string_agg(format('%I', attname), ', ' ORDER BY attnum)
      INTO v_cols
      FROM pg_attribute
     WHERE attrelid = 'public.app_dat_operacion_offline_idempotencia'::regclass
       AND attnum > 0
       AND NOT attisdropped;
    IF v_cols IS NOT NULL THEN
        EXECUTE format(
            'REVOKE ALL (%s) ON TABLE public.app_dat_operacion_offline_idempotencia FROM PUBLIC, anon, authenticated',
            v_cols
        );
    END IF;
END;
$idempotencia_cols$;


-- 3) Verificacion: authenticated conserva solo SELECT; anon no ve nada.
DO $idempotencia_verify$
BEGIN
    IF NOT has_table_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'SELECT')
       OR has_table_privilege('anon', 'public.app_dat_operacion_offline_idempotencia', 'SELECT')
       OR has_any_column_privilege('anon', 'public.app_dat_operacion_offline_idempotencia', 'SELECT')
       OR has_any_column_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'INSERT')
       OR has_any_column_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'UPDATE')
       OR has_table_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'DELETE')
       OR has_table_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'TRUNCATE')
       OR has_table_privilege('authenticated', 'public.app_dat_operacion_offline_idempotencia', 'TRIGGER') THEN
        RAISE EXCEPTION 'app_dat_operacion_offline_idempotencia conserva privilegios indebidos para anon/authenticated';
    END IF;
END;
$idempotencia_verify$;

-- ============================================================================
-- Fuente: m01_r0e_tienda_columnas_propuesta.sql
-- ============================================================================

REVOKE UPDATE ON TABLE public.app_dat_tienda FROM PUBLIC, anon, authenticated;

GRANT UPDATE (
    denominacion, direccion, ubicacion, imagen_url, phone,
    pais, estado, nombre_pais, nombre_estado, latitude, longitude,
    mostrar_en_catalogo, layout_catalogo, dias_trabajo,
    hora_apertura, hora_cierre, provincia
) ON TABLE public.app_dat_tienda TO authenticated;






REVOKE ALL ON FUNCTION public.fn_m01_vincular_tienda_carnaval(bigint,bigint) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_m01_vincular_tienda_carnaval(bigint,bigint) TO authenticated;

REVOKE ALL ON FUNCTION public.fn_m01_desvincular_tienda_carnaval(bigint) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_m01_desvincular_tienda_carnaval(bigint) TO authenticated;

REVOKE ALL ON FUNCTION public.fn_m01_validar_tienda_catalogo(bigint,boolean) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_m01_validar_tienda_catalogo(bigint,boolean) TO authenticated;

REVOKE ALL ON FUNCTION public.fn_m01_marcar_tienda_prueba(bigint,boolean) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_m01_marcar_tienda_prueba(bigint,boolean) TO authenticated;


-- Verificacion: tienda/operaciones/idempotencia.
SELECT pol.tablename, count(*) AS policies, c.relrowsecurity AS rls
FROM pg_policies pol
JOIN pg_class c ON c.relname = pol.tablename
JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = pol.schemaname
WHERE pol.schemaname='public'
  AND pol.tablename IN ('app_dat_tienda','app_dat_operaciones',
    'app_dat_operacion_offline_idempotencia')
GROUP BY pol.tablename, c.relrowsecurity
ORDER BY 1;

COMMIT;
