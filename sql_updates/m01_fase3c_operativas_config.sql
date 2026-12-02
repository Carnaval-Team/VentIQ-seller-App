-- ============================================================================
-- M01 FASE 3 PASO C — RLS/policies en tpv/almacen/cocina y
--  configuracion_tienda. ATENCION: config_tienda queda escribible solo por
--  gerente/dueno/superadmin; el TPV la lee si tiene acceso a la tienda.
--  Incluye la guarda exigir_lectura en sync_bundle / licencia /
--  moneda_consolidacion (bloque DO generico del archivo fuente).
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
-- Fuente: m01_r0c_policies_tpv_almacen_cocina_propuesta.sql
-- ============================================================================

-- Helpers de ambito derivado (los usan estas policies y las de roles R0c).



GRANT EXECUTE ON FUNCTION public.fn_m01_personal_tienda_de_almacen(bigint) TO authenticated;

GRANT EXECUTE ON FUNCTION public.fn_m01_personal_tienda_de_cocina(bigint) TO authenticated;


-- =====================================================
-- app_dat_tpv
-- =====================================================

DROP POLICY "Open access to tpv" ON public.app_dat_tpv;

DROP POLICY "all on tpv" ON public.app_dat_tpv;


CREATE POLICY m01_tpv_leer ON public.app_dat_tpv
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id_tienda));


CREATE POLICY m01_tpv_insertar ON public.app_dat_tpv
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        AND (id_almacen IS NULL
             OR public.fn_m01_personal_tienda_de_almacen(id_almacen) = id_tienda)
    );


CREATE POLICY m01_tpv_actualizar ON public.app_dat_tpv
    FOR UPDATE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda))
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        AND (id_almacen IS NULL
             OR public.fn_m01_personal_tienda_de_almacen(id_almacen) = id_tienda)
    );


CREATE POLICY m01_tpv_eliminar ON public.app_dat_tpv
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


REVOKE ALL ON TABLE public.app_dat_tpv FROM anon;


REVOKE UPDATE ON TABLE public.app_dat_tpv FROM authenticated;

GRANT UPDATE (denominacion, modo_servicentro, servicentro_columnas)
    ON TABLE public.app_dat_tpv TO authenticated;


-- =====================================================
-- app_dat_almacen
-- =====================================================

DROP POLICY "almacne" ON public.app_dat_almacen;


CREATE POLICY m01_almacen_leer ON public.app_dat_almacen
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id_tienda));


CREATE POLICY m01_almacen_insertar ON public.app_dat_almacen
    FOR INSERT TO authenticated
    WITH CHECK (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY m01_almacen_actualizar ON public.app_dat_almacen
    FOR UPDATE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda))
    WITH CHECK (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY m01_almacen_eliminar ON public.app_dat_almacen
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


REVOKE ALL ON TABLE public.app_dat_almacen FROM anon;


REVOKE UPDATE ON TABLE public.app_dat_almacen FROM authenticated;

GRANT UPDATE (denominacion, direccion, ubicacion, es_cocina)
    ON TABLE public.app_dat_almacen TO authenticated;


-- =====================================================
-- app_dat_cocina (RLS estaba desactivado)
-- =====================================================

ALTER TABLE public.app_dat_cocina ENABLE ROW LEVEL SECURITY;


CREATE POLICY m01_cocina_leer ON public.app_dat_cocina
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id_tienda));


CREATE POLICY m01_cocina_insertar ON public.app_dat_cocina
    FOR INSERT TO authenticated
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        AND (id_almacen IS NULL
             OR public.fn_m01_personal_tienda_de_almacen(id_almacen) = id_tienda)
    );


CREATE POLICY m01_cocina_actualizar ON public.app_dat_cocina
    FOR UPDATE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda))
    WITH CHECK (
        public.fn_config_tienda_puede_escribir(id_tienda)
        AND (id_almacen IS NULL
             OR public.fn_m01_personal_tienda_de_almacen(id_almacen) = id_tienda)
    );


CREATE POLICY m01_cocina_eliminar ON public.app_dat_cocina
    FOR DELETE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda));


REVOKE ALL ON TABLE public.app_dat_cocina FROM anon;


REVOKE UPDATE ON TABLE public.app_dat_cocina FROM authenticated;

GRANT UPDATE (denominacion, descripcion, impresora, orden, activa)
    ON TABLE public.app_dat_cocina TO authenticated;

-- ============================================================================
-- Fuente: configuracion_tienda_rls_propuesta.sql
-- ============================================================================




REVOKE ALL ON FUNCTION public.fn_config_tienda_puede_escribir(bigint) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_config_tienda_puede_leer(bigint) FROM PUBLIC, anon;

REVOKE ALL ON FUNCTION public.fn_config_tienda_exigir_lectura(bigint) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_config_tienda_puede_escribir(bigint) TO authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.fn_config_tienda_puede_leer(bigint) TO authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.fn_config_tienda_exigir_lectura(bigint) TO authenticated, service_role;


ALTER TABLE public.app_dat_configuracion_tienda ENABLE ROW LEVEL SECURITY;


CREATE POLICY config_tienda_select ON public.app_dat_configuracion_tienda
    FOR SELECT TO authenticated
    USING (public.fn_config_tienda_puede_leer(id_tienda));


CREATE POLICY config_tienda_insert ON public.app_dat_configuracion_tienda
    FOR INSERT TO authenticated
    WITH CHECK (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY config_tienda_update ON public.app_dat_configuracion_tienda
    FOR UPDATE TO authenticated
    USING (public.fn_config_tienda_puede_escribir(id_tienda))
    WITH CHECK (public.fn_config_tienda_puede_escribir(id_tienda));


CREATE POLICY config_tienda_delete ON public.app_dat_configuracion_tienda
    FOR DELETE TO authenticated
    USING (false);


REVOKE ALL ON TABLE public.app_dat_configuracion_tienda FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE ON TABLE public.app_dat_configuracion_tienda TO authenticated;


DO $guard_rpc$
DECLARE
    v_obj record;
    v_oid oid;
    v_def text;
    v_source text;
    v_new_source text;
    v_new_def text;
    v_guard text;
    v_language text;
BEGIN
    FOR v_obj IN
        SELECT * FROM (VALUES
            ('public.sync_bundle(bigint,bigint)', 'id_tienda_param'),
            ('public.fn_obtener_licencia_firmada(bigint)', 'p_id_tienda'),
            ('public.fn_moneda_consolidacion(bigint)', 'p_id_tienda')
        ) AS guarded(signature, store_argument)
    LOOP
        v_oid := v_obj.signature::regprocedure;
        SELECT pg_get_functiondef(p.oid), p.prosrc, l.lanname
        INTO v_def, v_source, v_language
        FROM pg_proc p JOIN pg_language l ON l.oid = p.prolang
        WHERE p.oid = v_oid;

        v_guard := format('    PERFORM public.fn_config_tienda_exigir_lectura(%I);', v_obj.store_argument);

        IF v_obj.signature = 'public.sync_bundle(bigint,bigint)' THEN
            v_guard := v_guard || E'\n' || $guard$
    IF id_tpv_param IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_tpv t
        WHERE t.id = id_tpv_param AND t.id_tienda = id_tienda_param
    ) THEN
        RAISE EXCEPTION 'TPV no pertenece a la tienda solicitada' USING ERRCODE = '42501';
    END IF;
$guard$;
        END IF;

        IF v_language = 'plpgsql' THEN
            v_new_source := regexp_replace(
                v_source,
                E'(^|\n)([ \t]*)BEGIN([ \t]*\r?\n)',
                E'\\1\\2BEGIN\\3' || v_guard || E'\n',
                'i'
            );
            IF v_new_source = v_source THEN
                RAISE EXCEPTION 'No se encontro BEGIN principal en %', v_obj.signature;
            END IF;
            v_new_def := replace(v_def, v_source, v_new_source);
        ELSIF v_language = 'sql' AND v_obj.signature = 'public.fn_moneda_consolidacion(bigint)' THEN
            v_new_source := E'\n#variable_conflict use_column\nBEGIN\n'
                || v_guard || E'\n    RETURN QUERY\n' || v_source || E'\nEND;\n';
            v_new_def := replace(v_def, v_source, v_new_source);
            v_new_def := replace(v_new_def, E'LANGUAGE sql\n', E'LANGUAGE plpgsql\n');
        ELSE
            RAISE EXCEPTION 'Lenguaje no previsto en %', v_obj.signature;
        END IF;

        IF v_new_def = v_def OR position(v_guard IN v_new_def) = 0 THEN
            RAISE EXCEPTION 'No se construyo guarda verificable en %', v_obj.signature;
        END IF;
        EXECUTE v_new_def;
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', v_obj.signature);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', v_obj.signature);
    END LOOP;
END;
$guard_rpc$;


-- Verificacion: policies m01_* + RLS en tablas operativas.
SELECT pol.tablename, count(*) AS policies, c.relrowsecurity AS rls
FROM pg_policies pol
JOIN pg_class c ON c.relname = pol.tablename
JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = pol.schemaname
WHERE pol.schemaname='public'
  AND pol.tablename IN ('app_dat_tpv','app_dat_almacen','app_dat_cocina',
    'app_dat_configuracion_tienda')
GROUP BY pol.tablename, c.relrowsecurity
ORDER BY 1;

COMMIT;
