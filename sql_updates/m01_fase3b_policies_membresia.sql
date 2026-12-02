-- ============================================================================
-- M01 FASE 3 PASO B — RLS/policies de membresia (dueno, trabajadores,
--  vendedor, RRHH, almacenero, gerente, supervisor, auditor, jefe_cocina,
--  seg_roll). Sustituye las policies publicas permisivas; acceso acotado por
--  tienda via fn_config_tienda_* y helpers fn_m01_personal_*.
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
-- Fuente: m01_r0a_duenos_propuesta.sql
-- ============================================================================


CREATE FUNCTION public.fn_m01_fuentes_puede_gestionar_duenos(p_id_tienda bigint)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
    SELECT p_id_tienda IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND (
           EXISTS (
               SELECT 1 FROM public.app_dat_dueno d
               WHERE d.id_tienda = p_id_tienda AND d.uuid = auth.uid()
           )
           OR EXISTS (
               SELECT 1 FROM public.app_dat_superadmin s
               WHERE s.uuid = auth.uid()
                 AND s.activo = true AND s.nivel_acceso = 1
           )
       );
$function$;

REVOKE ALL ON FUNCTION public.fn_m01_fuentes_puede_gestionar_duenos(bigint) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_m01_fuentes_puede_gestionar_duenos(bigint) TO authenticated, service_role;


ALTER TABLE public.app_dat_dueno ENABLE ROW LEVEL SECURITY;


DROP POLICY app_dat_dueno_select ON public.app_dat_dueno;

CREATE POLICY app_dat_dueno_select ON public.app_dat_dueno
    FOR SELECT TO authenticated
    USING (
        uuid = auth.uid()
        OR public.fn_m01_fuentes_puede_gestionar_duenos(id_tienda)
        OR public.fn_user_can_access_tienda(id_tienda)
    );


DROP POLICY app_dat_dueno_insert ON public.app_dat_dueno;

CREATE POLICY app_dat_dueno_insert ON public.app_dat_dueno
    FOR INSERT TO authenticated
    WITH CHECK (public.fn_m01_fuentes_puede_gestionar_duenos(id_tienda));


DROP POLICY app_dat_dueno_update ON public.app_dat_dueno;

CREATE POLICY app_dat_dueno_update ON public.app_dat_dueno
    FOR UPDATE TO authenticated
    USING (public.fn_m01_fuentes_puede_gestionar_duenos(id_tienda))
    WITH CHECK (public.fn_m01_fuentes_puede_gestionar_duenos(id_tienda));


DROP POLICY app_dat_dueno_delete ON public.app_dat_dueno;

CREATE POLICY app_dat_dueno_delete ON public.app_dat_dueno
    FOR DELETE TO authenticated
    USING (public.fn_m01_fuentes_puede_gestionar_duenos(id_tienda));


REVOKE ALL ON TABLE public.app_dat_dueno FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.app_dat_dueno TO authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.app_dat_dueno TO service_role;

-- ============================================================================
-- Fuente: m01_r0b_policies_personal_propuesta.sql
-- ============================================================================

-- =====================================================
-- Helpers de predicado (lectura y resolucion de ambito)
-- =====================================================




-- Las policies invocan estos helpers como el rol consultante.
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_es_recursos_humanos(bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_personal_tienda_para_vinculos(bigint, bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_personal_vendedor_id_tienda(bigint) TO authenticated;


-- =====================================================
-- app_dat_trabajadores
-- =====================================================

DROP POLICY "all workers" ON public.app_dat_trabajadores;

DROP POLICY "worker police select" ON public.app_dat_trabajadores;


CREATE POLICY m01_trabajadores_leer ON public.app_dat_trabajadores
    FOR SELECT TO authenticated
    USING (
        uuid = auth.uid()
        OR public.fn_config_tienda_puede_leer(id_tienda)
        OR public.fn_m01_personal_es_recursos_humanos(id_tienda)
    );


CREATE POLICY m01_trabajadores_insertar ON public.app_dat_trabajadores
    FOR INSERT TO authenticated
    WITH CHECK (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY m01_trabajadores_actualizar ON public.app_dat_trabajadores
    FOR UPDATE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda))
    WITH CHECK (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY m01_trabajadores_eliminar ON public.app_dat_trabajadores
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


REVOKE ALL ON TABLE public.app_dat_trabajadores FROM anon;


-- Identidad, rol, nomina y bajas solo por RPC privilegiada; el INVOKER
-- fn_editar_trabajador_basico conserva nombres/apellidos y el flag operativo.
REVOKE UPDATE ON TABLE public.app_dat_trabajadores FROM authenticated;

GRANT UPDATE (nombres, apellidos, maneja_apertura_control)
    ON TABLE public.app_dat_trabajadores TO authenticated;


-- =====================================================
-- app_dat_vendedor
-- =====================================================

DROP POLICY "Open access to vendedor" ON public.app_dat_vendedor;

DROP POLICY "all vednedor" ON public.app_dat_vendedor;

DROP POLICY "select all" ON public.app_dat_vendedor;


CREATE POLICY m01_vendedor_leer ON public.app_dat_vendedor
    FOR SELECT TO authenticated
    USING (
        uuid = auth.uid()
        OR public.fn_config_tienda_puede_leer(
            public.fn_m01_personal_vendedor_id_tienda(id))
    );


CREATE POLICY m01_vendedor_insertar ON public.app_dat_vendedor
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_tienda_para_vinculos(id_trabajador, id_tpv))
    );


CREATE POLICY m01_vendedor_actualizar ON public.app_dat_vendedor
    FOR UPDATE TO authenticated
    USING (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_vendedor_id_tienda(id)))
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_tienda_para_vinculos(id_trabajador, id_tpv)));


CREATE POLICY m01_vendedor_eliminar ON public.app_dat_vendedor
    FOR DELETE TO authenticated
    USING (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_vendedor_id_tienda(id)));


REVOKE ALL ON TABLE public.app_dat_vendedor FROM anon;

-- quedan editables directamente los campos operativos de administracion.
REVOKE UPDATE ON TABLE public.app_dat_vendedor FROM authenticated;

GRANT UPDATE (numero_confirmacion, permitir_customizar_precio_venta)
    ON TABLE public.app_dat_vendedor TO authenticated;

-- ============================================================================
-- Fuente: m01_r0b_policies_recursos_humanos_propuesta.sql
-- ============================================================================

ALTER TABLE public.app_dat_recursos_humanos ENABLE ROW LEVEL SECURITY;


CREATE POLICY m01_rrhh_leer ON public.app_dat_recursos_humanos
    FOR SELECT TO authenticated
    USING (
        uuid = auth.uid()
        OR public.fn_config_tienda_puede_leer(id_tienda)
        OR public.fn_m01_personal_es_recursos_humanos(id_tienda)
    );


CREATE POLICY m01_rrhh_insertar ON public.app_dat_recursos_humanos
    FOR INSERT TO authenticated
    WITH CHECK (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY m01_rrhh_eliminar ON public.app_dat_recursos_humanos
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


REVOKE ALL ON TABLE public.app_dat_recursos_humanos FROM anon;

GRANT SELECT, INSERT, DELETE ON TABLE public.app_dat_recursos_humanos TO authenticated;

-- ============================================================================
-- Fuente: m01_r0c_policies_roles_propuesta.sql
-- ============================================================================


GRANT EXECUTE ON FUNCTION public.fn_m01_personal_tienda_de_trabajador(bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_is_superadmin_full_access() TO authenticated;


-- =====================================================
-- app_dat_almacenero (ambito = almacen -> tienda)
-- =====================================================

DROP POLICY "almacenero" ON public.app_dat_almacenero;


CREATE POLICY m01_almacenero_leer ON public.app_dat_almacenero
    FOR SELECT TO authenticated
    USING (
        uuid = auth.uid()
        OR public.fn_config_tienda_puede_leer(
            public.fn_m01_personal_tienda_de_almacen(id_almacen))
    );


CREATE POLICY m01_almacenero_insertar ON public.app_dat_almacenero
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_tienda_de_almacen(id_almacen))
        AND (id_trabajador IS NULL
             OR public.fn_m01_personal_tienda_de_trabajador(id_trabajador)
                = public.fn_m01_personal_tienda_de_almacen(id_almacen))
    );


CREATE POLICY m01_almacenero_eliminar ON public.app_dat_almacenero
    FOR DELETE TO authenticated
    USING (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_tienda_de_almacen(id_almacen))
    );


REVOKE ALL ON TABLE public.app_dat_almacenero FROM anon;

GRANT SELECT, INSERT, DELETE ON TABLE public.app_dat_almacenero TO authenticated;

REVOKE UPDATE ON TABLE public.app_dat_almacenero FROM authenticated;


-- =====================================================
-- app_dat_jefe_cocina (RLS estaba desactivado; ambito = cocina -> tienda)
-- =====================================================

ALTER TABLE public.app_dat_jefe_cocina ENABLE ROW LEVEL SECURITY;


CREATE POLICY m01_jefe_cocina_leer ON public.app_dat_jefe_cocina
    FOR SELECT TO authenticated
    USING (
        uuid = auth.uid()
        OR public.fn_config_tienda_puede_leer(
            public.fn_m01_personal_tienda_de_cocina(id_cocina))
    );


CREATE POLICY m01_jefe_cocina_insertar ON public.app_dat_jefe_cocina
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_tienda_de_cocina(id_cocina))
        AND (id_trabajador IS NULL
             OR public.fn_m01_personal_tienda_de_trabajador(id_trabajador)
                = public.fn_m01_personal_tienda_de_cocina(id_cocina))
    );


CREATE POLICY m01_jefe_cocina_actualizar ON public.app_dat_jefe_cocina
    FOR UPDATE TO authenticated
    USING (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_tienda_de_cocina(id_cocina)))
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_tienda_de_cocina(id_cocina)));


CREATE POLICY m01_jefe_cocina_eliminar ON public.app_dat_jefe_cocina
    FOR DELETE TO authenticated
    USING (
        public.fn_config_tienda_puede_escribir(
            public.fn_m01_personal_tienda_de_cocina(id_cocina))
    );


REVOKE ALL ON TABLE public.app_dat_jefe_cocina FROM anon;

GRANT SELECT, INSERT, DELETE ON TABLE public.app_dat_jefe_cocina TO authenticated;

REVOKE UPDATE ON TABLE public.app_dat_jefe_cocina FROM authenticated;

GRANT UPDATE (es_jefe) ON TABLE public.app_dat_jefe_cocina TO authenticated;


-- =====================================================
-- app_dat_supervisor y auditor (RLS estaba desactivado)
-- =====================================================

ALTER TABLE public.app_dat_supervisor ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.auditor ENABLE ROW LEVEL SECURITY;


CREATE POLICY m01_supervisor_leer ON public.app_dat_supervisor
    FOR SELECT TO authenticated
    USING (uuid = auth.uid() OR public.fn_config_tienda_puede_leer(id_tienda));


CREATE POLICY m01_supervisor_insertar ON public.app_dat_supervisor
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        AND (id_trabajador IS NULL
             OR public.fn_m01_personal_tienda_de_trabajador(id_trabajador) = id_tienda)
    );


CREATE POLICY m01_supervisor_eliminar ON public.app_dat_supervisor
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY m01_auditor_leer ON public.auditor
    FOR SELECT TO authenticated
    USING (uuid = auth.uid() OR public.fn_config_tienda_puede_leer(id_tienda));


CREATE POLICY m01_auditor_insertar ON public.auditor
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        AND (id_trabajador IS NULL
             OR public.fn_m01_personal_tienda_de_trabajador(id_trabajador) = id_tienda)
    );


CREATE POLICY m01_auditor_eliminar ON public.auditor
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


REVOKE ALL ON TABLE public.app_dat_supervisor FROM anon;

REVOKE ALL ON TABLE public.auditor FROM anon;

GRANT SELECT, INSERT, DELETE ON TABLE public.app_dat_supervisor TO authenticated;

GRANT SELECT, INSERT, DELETE ON TABLE public.auditor TO authenticated;

REVOKE UPDATE ON TABLE public.app_dat_supervisor FROM authenticated;

REVOKE UPDATE ON TABLE public.auditor FROM authenticated;


-- =====================================================
-- app_dat_gerente
-- =====================================================

DROP POLICY "geneente" ON public.app_dat_gerente;


CREATE POLICY m01_gerente_leer ON public.app_dat_gerente
    FOR SELECT TO authenticated
    USING (uuid = auth.uid() OR public.fn_config_tienda_puede_leer(id_tienda));


CREATE POLICY m01_gerente_insertar ON public.app_dat_gerente
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        AND (id_trabajador IS NULL
             OR public.fn_m01_personal_tienda_de_trabajador(id_trabajador) = id_tienda)
    );


CREATE POLICY m01_gerente_eliminar ON public.app_dat_gerente
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


REVOKE ALL ON TABLE public.app_dat_gerente FROM anon;

GRANT SELECT, INSERT, DELETE ON TABLE public.app_dat_gerente TO authenticated;

REVOKE UPDATE ON TABLE public.app_dat_gerente FROM authenticated;


-- =====================================================
-- seg_roll (etiquetas de rol; filas globales solo superadmin full)
-- =====================================================

DROP POLICY "seg_toll" ON public.seg_roll;


CREATE POLICY m01_seg_roll_leer ON public.seg_roll
    FOR SELECT TO authenticated
    USING (
        id_tienda IS NULL
        OR public.fn_config_tienda_puede_leer(id_tienda)
    );


CREATE POLICY m01_seg_roll_insertar ON public.seg_roll
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        OR (id_tienda IS NULL AND public.fn_is_superadmin_full_access())
    );


CREATE POLICY m01_seg_roll_actualizar ON public.seg_roll
    FOR UPDATE TO authenticated
    USING (
        public.fn_config_tienda_puede_escribir(id_tienda)
        OR (id_tienda IS NULL AND public.fn_is_superadmin_full_access()))
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        OR (id_tienda IS NULL AND public.fn_is_superadmin_full_access()));


CREATE POLICY m01_seg_roll_eliminar ON public.seg_roll
    FOR DELETE TO authenticated
    USING (
        public.fn_config_tienda_puede_escribir(id_tienda)
        OR (id_tienda IS NULL AND public.fn_is_superadmin_full_access()));


REVOKE ALL ON TABLE public.seg_roll FROM anon;

REVOKE UPDATE ON TABLE public.seg_roll FROM authenticated;

GRANT UPDATE (denominacion, descripcion) ON TABLE public.seg_roll TO authenticated;


-- Verificacion: policies m01_* por tabla y RLS activo.
SELECT pol.tablename, count(*) AS policies, c.relrowsecurity AS rls
FROM pg_policies pol
JOIN pg_class c ON c.relname = pol.tablename
JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = pol.schemaname
WHERE pol.schemaname='public'
  AND pol.tablename IN ('app_dat_dueno','app_dat_trabajadores','app_dat_vendedor',
    'app_dat_recursos_humanos','app_dat_almacenero','app_dat_gerente',
    'app_dat_supervisor','auditor','app_dat_jefe_cocina','seg_roll')
GROUP BY pol.tablename, c.relrowsecurity
ORDER BY 1;

COMMIT;
