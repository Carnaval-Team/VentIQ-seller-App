-- ============================================================================
-- M01 LOTE FUNCIONES-ONLY para main (expansion, sin contrato).
-- Generado: extrae solo los CREATE FUNCTION de los scripts de propuesta M01
-- (misma fuente aplicada en newa). NO toca RLS, policies, triggers, ni
-- REVOKE/ALTER de funciones legacy. Es aditivo: solo crea funciones fn_m01_*
-- que faltan en main y ajusta sus propios GRANT/REVOKE segun ACL de newa.
-- Requiere ejecutar como postgres en el SQL Editor de Supabase.
-- ============================================================================
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';
    END IF;
    IF to_regprocedure('public.fn_config_tienda_puede_escribir(bigint)') IS NULL
       OR to_regprocedure('public.fn_config_tienda_puede_leer(bigint)') IS NULL
       OR to_regprocedure('public.fn_is_superadmin_full_access()') IS NULL THEN
        RAISE EXCEPTION 'Faltan predicados S01 (fn_config_tienda_* / superadmin)';
    END IF;
    IF to_regclass('public.app_dat_operacion_offline_idempotencia') IS NULL THEN
        RAISE EXCEPTION 'Falta app_dat_operacion_offline_idempotencia';
    END IF;
    IF (SELECT count(*) FROM pg_attribute WHERE attrelid='public.app_dat_operacion_offline_idempotencia'::regclass AND attname IN ('m01_solicitud','m01_id_tienda')) <> 2 THEN
        RAISE EXCEPTION 'Faltan columnas m01_solicitud/m01_id_tienda en idempotencia';
    END IF;
END;
$preflight$;

-- [fn_m01_personal_tienda_de_trabajador] fuente: m01_r0c_policies_roles_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_tienda_de_trabajador(
    p_id_trabajador bigint
)
RETURNS bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
    SELECT w.id_tienda FROM public.app_dat_trabajadores w WHERE w.id = p_id_trabajador;
$function$;

-- [fn_m01_personal_tienda_de_almacen] fuente: m01_r0c_policies_tpv_almacen_cocina_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_tienda_de_almacen(
    p_id_almacen bigint
)
RETURNS bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
    SELECT a.id_tienda FROM public.app_dat_almacen a WHERE a.id = p_id_almacen;
$function$;

-- [fn_m01_personal_tienda_de_cocina] fuente: m01_r0c_policies_tpv_almacen_cocina_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_tienda_de_cocina(
    p_id_cocina bigint
)
RETURNS bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
    SELECT c.id_tienda FROM public.app_dat_cocina c WHERE c.id = p_id_cocina;
$function$;

-- [fn_m01_personal_tienda_para_vinculos] fuente: m01_r0b_policies_personal_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_tienda_para_vinculos(
    p_id_trabajador bigint,
    p_id_tpv bigint
)
RETURNS bigint
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_worker_store bigint;
    v_tpv_store bigint;
BEGIN
    IF p_id_trabajador IS NOT NULL THEN
        SELECT w.id_tienda INTO v_worker_store
        FROM public.app_dat_trabajadores w
        WHERE w.id = p_id_trabajador;
    END IF;
    IF p_id_tpv IS NOT NULL THEN
        SELECT t.id_tienda INTO v_tpv_store
        FROM public.app_dat_tpv t
        WHERE t.id = p_id_tpv;
    END IF;
    IF v_worker_store IS NOT NULL AND v_tpv_store IS NOT NULL
       AND v_worker_store IS DISTINCT FROM v_tpv_store THEN
        RETURN NULL;
    END IF;
    RETURN COALESCE(v_worker_store, v_tpv_store);
END;
$function$;

-- [fn_m01_personal_vendedor_id_tienda] fuente: m01_r0b_policies_personal_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_vendedor_id_tienda(
    p_id_vendedor bigint
)
RETURNS bigint
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_id_trabajador bigint;
    v_id_tpv bigint;
BEGIN
    SELECT v.id_trabajador, v.id_tpv
    INTO v_id_trabajador, v_id_tpv
    FROM public.app_dat_vendedor v
    WHERE v.id = p_id_vendedor;
    RETURN public.fn_m01_personal_tienda_para_vinculos(v_id_trabajador, v_id_tpv);
END;
$function$;

-- [fn_m01_personal_es_recursos_humanos] fuente: m01_r0b_policies_personal_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_es_recursos_humanos(
    p_id_tienda bigint
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
    SELECT p_id_tienda IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND EXISTS (
           SELECT 1 FROM public.app_dat_recursos_humanos rh
           WHERE rh.id_tienda = p_id_tienda
             AND rh.uuid = auth.uid()
       );
$function$;

-- [fn_m01_personal_exigir_reasignacion_vendedor] fuente: m01_r0b_guard_reasignacion_vendedor_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_exigir_reasignacion_vendedor(
    p_id_vendedor bigint,
    p_id_tpv bigint
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_uuid uuid;
    v_worker_id bigint;
    v_old_tpv_id bigint;
    v_worker_uuid uuid;
    v_worker_store bigint;
    v_old_tpv_store bigint;
    v_old_store bigint;
    v_new_store bigint;
BEGIN
    IF auth.uid() IS NULL OR p_id_vendedor IS NULL THEN
        RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
    END IF;

    SELECT v.uuid, v.id_trabajador, v.id_tpv
    INTO v_uuid, v_worker_id, v_old_tpv_id
    FROM public.app_dat_vendedor v
    WHERE v.id = p_id_vendedor
    FOR UPDATE;

    IF NOT FOUND OR v_uuid IS NULL THEN
        RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
    END IF;

    IF v_worker_id IS NOT NULL THEN
        SELECT w.uuid, w.id_tienda INTO v_worker_uuid, v_worker_store
        FROM public.app_dat_trabajadores w
        WHERE w.id = v_worker_id
        FOR SHARE;
        IF NOT FOUND OR v_worker_store IS NULL
           OR (v_worker_uuid IS NOT NULL AND v_worker_uuid IS DISTINCT FROM v_uuid) THEN
            RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
        END IF;
    END IF;

    IF v_old_tpv_id IS NOT NULL THEN
        SELECT t.id_tienda INTO v_old_tpv_store
        FROM public.app_dat_tpv t WHERE t.id = v_old_tpv_id
        FOR SHARE;
        IF NOT FOUND OR v_old_tpv_store IS NULL THEN
            RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
        END IF;
    END IF;

    IF v_worker_store IS NOT NULL AND v_old_tpv_store IS NOT NULL
       AND v_worker_store IS DISTINCT FROM v_old_tpv_store THEN
        RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
    END IF;

    v_old_store := COALESCE(v_worker_store, v_old_tpv_store);
    IF v_old_store IS NULL OR public.fn_config_tienda_puede_escribir(v_old_store) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
    END IF;

    IF p_id_tpv IS NULL THEN
        v_new_store := v_worker_store;
    ELSE
        SELECT t.id_tienda INTO v_new_store
        FROM public.app_dat_tpv t WHERE t.id = p_id_tpv
        FOR SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
        END IF;
    END IF;

    IF v_new_store IS NULL
       OR public.fn_config_tienda_puede_escribir(v_new_store) IS DISTINCT FROM true
       OR (v_worker_store IS NOT NULL AND v_worker_store IS DISTINCT FROM v_new_store) THEN
        RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
    END IF;
END;
$function$;

-- [fn_m01_personal_reasignar_vendedor] fuente: m01_r0b_rpc_reasignacion_vendedor_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_reasignar_vendedor(
    p_id_vendedor bigint,
    p_id_tpv bigint
)
RETURNS boolean
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    PERFORM public.fn_m01_personal_exigir_reasignacion_vendedor(
        p_id_vendedor,
        p_id_tpv
    );

    UPDATE public.app_dat_vendedor v
       SET id_tpv = p_id_tpv
     WHERE v.id = p_id_vendedor;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No autorizado para modificar este vendedor' USING ERRCODE = '42501';
    END IF;

    RETURN true;
END;
$function$;

-- [fn_m01_personal_vincular_usuario_trabajador] fuente: m01_r0b_identidad_trabajador_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_vincular_usuario_trabajador(
    p_id_trabajador bigint,
    p_uuid uuid
)
RETURNS boolean
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_old_uuid uuid;
    v_id_tienda bigint;
    v_deleted_at timestamptz;
BEGIN
    IF auth.uid() IS NULL OR p_id_trabajador IS NULL OR p_uuid IS NULL THEN
        RAISE EXCEPTION 'No autorizado para modificar este trabajador' USING ERRCODE = '42501';
    END IF;

    SELECT w.uuid, w.id_tienda, w.deleted_at
    INTO v_old_uuid, v_id_tienda, v_deleted_at
    FROM public.app_dat_trabajadores w
    WHERE w.id = p_id_trabajador
    FOR UPDATE;

    IF NOT FOUND OR v_id_tienda IS NULL OR v_deleted_at IS NOT NULL
       OR public.fn_config_tienda_puede_escribir(v_id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'No autorizado para modificar este trabajador' USING ERRCODE = '42501';
    END IF;

    IF v_old_uuid IS NOT DISTINCT FROM p_uuid THEN
        RETURN true;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p_uuid) THEN
        RAISE EXCEPTION 'No autorizado para modificar este trabajador' USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.app_dat_trabajadores w2
        WHERE w2.uuid = p_uuid
          AND w2.id <> p_id_trabajador
          AND w2.deleted_at IS NULL
    ) THEN
        RAISE EXCEPTION 'No autorizado para modificar este trabajador' USING ERRCODE = '42501';
    END IF;

    IF EXISTS (SELECT 1 FROM public.app_dat_dueno d WHERE d.id_trabajador = p_id_trabajador)
       OR (v_old_uuid IS NOT NULL AND EXISTS (
           SELECT 1 FROM public.app_dat_superadmin s WHERE s.uuid = v_old_uuid
       )) THEN
        RAISE EXCEPTION 'No autorizado para modificar este trabajador' USING ERRCODE = '42501';
    END IF;

    UPDATE public.app_dat_trabajadores
       SET uuid = p_uuid
     WHERE id = p_id_trabajador;

    UPDATE public.app_dat_vendedor
       SET uuid = p_uuid
     WHERE id_trabajador = p_id_trabajador
       AND uuid IS DISTINCT FROM p_uuid;

    UPDATE public.app_dat_almacenero
       SET uuid = p_uuid
     WHERE id_trabajador = p_id_trabajador
       AND uuid IS DISTINCT FROM p_uuid;

    UPDATE public.app_dat_supervisor
       SET uuid = p_uuid
     WHERE id_trabajador = p_id_trabajador
       AND uuid IS DISTINCT FROM p_uuid;

    UPDATE public.auditor
       SET uuid = p_uuid
     WHERE id_trabajador = p_id_trabajador
       AND uuid IS DISTINCT FROM p_uuid;

    UPDATE public.app_dat_gerente
       SET uuid = p_uuid
     WHERE id_trabajador = p_id_trabajador
       AND uuid IS DISTINCT FROM p_uuid;

    UPDATE public.app_dat_jefe_cocina
       SET uuid = p_uuid
     WHERE id_trabajador = p_id_trabajador
       AND uuid IS DISTINCT FROM p_uuid;

    UPDATE public.app_dat_recursos_humanos
       SET uuid = p_uuid
     WHERE id_trabajador = p_id_trabajador
       AND uuid IS DISTINCT FROM p_uuid;

    RETURN true;
END;
$function$;

-- [fn_m01_personal_desvincular_usuario_trabajador] fuente: m01_r0b_desvincular_usuario_propuesta.sql
CREATE FUNCTION public.fn_m01_personal_desvincular_usuario_trabajador(
    p_trabajador_id bigint,
    p_id_tienda bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_uuid uuid;
    v_store bigint;
    v_deleted timestamptz;
BEGIN
    IF auth.uid() IS NULL OR p_trabajador_id IS NULL OR p_id_tienda IS NULL THEN
        RAISE EXCEPTION 'No autorizado para modificar este trabajador' USING ERRCODE = '42501';
    END IF;
    SELECT w.uuid, w.id_tienda, w.deleted_at
    INTO v_uuid, v_store, v_deleted
    FROM public.app_dat_trabajadores w
    WHERE w.id = p_trabajador_id
    FOR UPDATE;
    IF NOT FOUND OR v_store IS NULL OR v_store IS DISTINCT FROM p_id_tienda
       OR v_deleted IS NOT NULL
       OR public.fn_config_tienda_puede_escribir(v_store) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'No autorizado para modificar este trabajador' USING ERRCODE = '42501';
    END IF;
    IF EXISTS (SELECT 1 FROM public.app_dat_dueno d WHERE d.id_trabajador = p_trabajador_id)
       OR (v_uuid IS NOT NULL AND EXISTS (
           SELECT 1 FROM public.app_dat_superadmin s WHERE s.uuid = v_uuid
       )) THEN
        RAISE EXCEPTION 'No autorizado para modificar este trabajador' USING ERRCODE = '42501';
    END IF;
    IF v_uuid IS NULL THEN
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    UPDATE public.app_dat_trabajadores
       SET uuid = NULL
     WHERE id = p_trabajador_id;
    UPDATE public.app_dat_vendedor
       SET uuid = NULL
     WHERE id_trabajador = p_trabajador_id AND uuid IS NOT NULL;
    UPDATE public.app_dat_almacenero
       SET uuid = NULL
     WHERE id_trabajador = p_trabajador_id AND uuid IS NOT NULL;
    UPDATE public.app_dat_supervisor
       SET uuid = NULL
     WHERE id_trabajador = p_trabajador_id AND uuid IS NOT NULL;
    UPDATE public.auditor
       SET uuid = NULL
     WHERE id_trabajador = p_trabajador_id AND uuid IS NOT NULL;
    UPDATE public.app_dat_gerente
       SET uuid = NULL
     WHERE id_trabajador = p_trabajador_id AND uuid IS NOT NULL;
    UPDATE public.app_dat_jefe_cocina
       SET uuid = NULL
     WHERE id_trabajador = p_trabajador_id AND uuid IS NOT NULL;
    UPDATE public.app_dat_recursos_humanos
       SET uuid = NULL
     WHERE id_trabajador = p_trabajador_id AND uuid IS NOT NULL;
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_editar_trabajador_basico] fuente: m01_r0f_invoker_roles_propuesta.sql
CREATE FUNCTION public.fn_m01_editar_trabajador_basico(
    p_trabajador_id bigint,
    p_nombres text,
    p_apellidos text,
    p_uuid uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_tienda bigint;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Actor no autenticado';
    END IF;
    IF p_uuid IS NOT NULL THEN
        RAISE EXCEPTION 'La identidad se gestiona por fn_m01_personal_vincular_usuario_trabajador';
    END IF;
    SELECT t.id_tienda INTO v_tienda
    FROM public.app_dat_trabajadores t
    WHERE t.id = p_trabajador_id AND t.deleted_at IS NULL
    FOR UPDATE OF t;
    IF v_tienda IS NULL THEN
        RAISE EXCEPTION 'Trabajador % inexistente o eliminado', p_trabajador_id;
    END IF;
    IF NOT public.fn_config_tienda_puede_escribir(v_tienda) THEN
        RAISE EXCEPTION 'Sin permiso de administracion en la tienda del trabajador';
    END IF;
    RETURN public.fn_editar_trabajador_basico(p_trabajador_id, p_nombres, p_apellidos, NULL);
END;
$function$;

-- [fn_m01_agregar_rol_trabajador] fuente: m01_r0f_invoker_roles_propuesta.sql
CREATE FUNCTION public.fn_m01_agregar_rol_trabajador(
    p_trabajador_id bigint,
    p_id_tienda bigint,
    p_tipo_rol text,
    p_usuario_uuid uuid,
    p_tpv_id bigint DEFAULT NULL,
    p_almacen_id bigint DEFAULT NULL,
    p_numero_confirmacion text DEFAULT NULL,
    p_id_cocina bigint DEFAULT NULL,
    p_es_jefe_cocina boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_tienda bigint;
    v_uuid uuid;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Actor no autenticado';
    END IF;
    IF lower(coalesce(p_tipo_rol, '')) = 'dueno' THEN
        RAISE EXCEPTION 'El rol dueno no se concede por esta via';
    END IF;
    SELECT t.id_tienda, t.uuid INTO v_tienda, v_uuid
    FROM public.app_dat_trabajadores t
    WHERE t.id = p_trabajador_id AND t.deleted_at IS NULL
    FOR UPDATE OF t;
    IF v_tienda IS NULL THEN
        RAISE EXCEPTION 'Trabajador % inexistente o eliminado', p_trabajador_id;
    END IF;
    IF p_id_tienda IS DISTINCT FROM v_tienda
       OR p_usuario_uuid IS DISTINCT FROM v_uuid THEN
        RAISE EXCEPTION 'Tienda o uuid incoherentes con el trabajador en DB';
    END IF;
    IF NOT public.fn_config_tienda_puede_escribir(v_tienda) THEN
        RAISE EXCEPTION 'Sin permiso de administracion en la tienda del trabajador';
    END IF;
    IF p_tpv_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_tpv
        WHERE id = p_tpv_id AND id_tienda = v_tienda AND deleted_at IS NULL
    ) THEN
        RAISE EXCEPTION 'TPV % no pertenece a la tienda del trabajador', p_tpv_id;
    END IF;
    IF p_almacen_id IS NOT NULL
       AND public.fn_m01_personal_tienda_de_almacen(p_almacen_id) IS DISTINCT FROM v_tienda THEN
        RAISE EXCEPTION 'Almacen % no pertenece a la tienda del trabajador', p_almacen_id;
    END IF;
    IF p_id_cocina IS NOT NULL
       AND public.fn_m01_personal_tienda_de_cocina(p_id_cocina) IS DISTINCT FROM v_tienda THEN
        RAISE EXCEPTION 'Cocina % no pertenece a la tienda del trabajador', p_id_cocina;
    END IF;
    RETURN public.fn_agregar_rol_trabajador(
        p_trabajador_id, v_tienda, p_tipo_rol, v_uuid,
        p_tpv_id, p_almacen_id, p_numero_confirmacion, p_id_cocina, p_es_jefe_cocina
    );
END;
$function$;

-- [fn_m01_actualizar_datos_rol_trabajador] fuente: m01_r0f_invoker_roles_propuesta.sql
CREATE FUNCTION public.fn_m01_actualizar_datos_rol_trabajador(
    p_trabajador_id bigint,
    p_tipo_rol text,
    p_tpv_id bigint DEFAULT NULL,
    p_almacen_id bigint DEFAULT NULL,
    p_numero_confirmacion text DEFAULT NULL,
    p_id_cocina bigint DEFAULT NULL,
    p_es_jefe_cocina boolean DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_tienda bigint;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Actor no autenticado';
    END IF;
    IF lower(coalesce(p_tipo_rol, '')) = 'dueno' THEN
        RAISE EXCEPTION 'El rol dueno no se gestiona por esta via';
    END IF;
    SELECT t.id_tienda INTO v_tienda
    FROM public.app_dat_trabajadores t
    WHERE t.id = p_trabajador_id AND t.deleted_at IS NULL
    FOR UPDATE OF t;
    IF v_tienda IS NULL THEN
        RAISE EXCEPTION 'Trabajador % inexistente o eliminado', p_trabajador_id;
    END IF;
    IF NOT public.fn_config_tienda_puede_escribir(v_tienda) THEN
        RAISE EXCEPTION 'Sin permiso de administracion en la tienda del trabajador';
    END IF;
    IF p_tpv_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_tpv
        WHERE id = p_tpv_id AND id_tienda = v_tienda AND deleted_at IS NULL
    ) THEN
        RAISE EXCEPTION 'TPV % no pertenece a la tienda del trabajador', p_tpv_id;
    END IF;
    IF p_almacen_id IS NOT NULL
       AND public.fn_m01_personal_tienda_de_almacen(p_almacen_id) IS DISTINCT FROM v_tienda THEN
        RAISE EXCEPTION 'Almacen % no pertenece a la tienda del trabajador', p_almacen_id;
    END IF;
    IF p_id_cocina IS NOT NULL
       AND public.fn_m01_personal_tienda_de_cocina(p_id_cocina) IS DISTINCT FROM v_tienda THEN
        RAISE EXCEPTION 'Cocina % no pertenece a la tienda del trabajador', p_id_cocina;
    END IF;
    RETURN public.fn_actualizar_datos_rol_trabajador(
        p_trabajador_id, p_tipo_rol, p_tpv_id, p_almacen_id,
        p_numero_confirmacion, p_id_cocina, p_es_jefe_cocina
    );
END;
$function$;

-- [fn_m01_eliminar_rol_trabajador] fuente: m01_r0f_invoker_roles_propuesta.sql
CREATE FUNCTION public.fn_m01_eliminar_rol_trabajador(
    p_trabajador_id bigint,
    p_tipo_rol text,
    p_id_cocina bigint DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_tienda bigint;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Actor no autenticado';
    END IF;
    IF lower(coalesce(p_tipo_rol, '')) = 'dueno' THEN
        RAISE EXCEPTION 'El rol dueno no se gestiona por esta via';
    END IF;
    SELECT t.id_tienda INTO v_tienda
    FROM public.app_dat_trabajadores t
    WHERE t.id = p_trabajador_id AND t.deleted_at IS NULL
    FOR UPDATE OF t;
    IF v_tienda IS NULL THEN
        RAISE EXCEPTION 'Trabajador % inexistente o eliminado', p_trabajador_id;
    END IF;
    IF NOT public.fn_config_tienda_puede_escribir(v_tienda) THEN
        RAISE EXCEPTION 'Sin permiso de administracion en la tienda del trabajador';
    END IF;
    IF p_id_cocina IS NOT NULL
       AND public.fn_m01_personal_tienda_de_cocina(p_id_cocina) IS DISTINCT FROM v_tienda THEN
        RAISE EXCEPTION 'Cocina % no pertenece a la tienda del trabajador', p_id_cocina;
    END IF;
    RETURN public.fn_eliminar_rol_trabajador(p_trabajador_id, p_tipo_rol, p_id_cocina);
END;
$function$;

-- [fn_m01_asignar_vendedor] fuente: m01_r0d_entradas_protegidas_propuesta.sql
CREATE FUNCTION public.fn_m01_asignar_vendedor(
    p_uuid_usuario uuid,
    p_id_tienda bigint,
    p_id_tpv bigint DEFAULT NULL,
    p_id_trabajador bigint DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_uuid_usuario IS NULL
       OR public.fn_config_tienda_puede_escribir(p_id_tienda) IS DISTINCT FROM true
       OR (p_id_trabajador IS NOT NULL
           AND public.fn_m01_personal_tienda_de_trabajador(p_id_trabajador) IS DISTINCT FROM p_id_tienda)
       OR (p_id_tpv IS NOT NULL
           AND (SELECT t.id_tienda FROM public.app_dat_tpv t WHERE t.id = p_id_tpv) IS DISTINCT FROM p_id_tienda) THEN
        RAISE EXCEPTION 'No autorizado para esta asignacion' USING ERRCODE = '42501';
    END IF;
    RETURN public.fn_asignar_vendedor(p_uuid_usuario, p_id_tienda, p_id_tpv, p_id_trabajador);
END;
$function$;

-- [fn_m01_desasignar_vendedor] fuente: m01_r0d_entradas_protegidas_propuesta.sql
CREATE FUNCTION public.fn_m01_desasignar_vendedor(
    p_uuid_usuario uuid,
    p_id_tienda bigint
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_uuid_usuario IS NULL
       OR public.fn_config_tienda_puede_escribir(p_id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'No autorizado para esta asignacion' USING ERRCODE = '42501';
    END IF;
    RETURN public.fn_desasignar_vendedor(p_uuid_usuario, p_id_tienda);
END;
$function$;

-- [fn_m01_asignar_supervisor] fuente: m01_r0d_entradas_protegidas_propuesta.sql
CREATE FUNCTION public.fn_m01_asignar_supervisor(
    p_uuid_usuario uuid,
    p_id_tienda bigint,
    p_id_trabajador bigint DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_uuid_usuario IS NULL
       OR public.fn_config_tienda_puede_escribir(p_id_tienda) IS DISTINCT FROM true
       OR (p_id_trabajador IS NOT NULL
           AND public.fn_m01_personal_tienda_de_trabajador(p_id_trabajador) IS DISTINCT FROM p_id_tienda) THEN
        RAISE EXCEPTION 'No autorizado para esta asignacion' USING ERRCODE = '42501';
    END IF;
    RETURN public.fn_asignar_supervisor(p_uuid_usuario, p_id_tienda, p_id_trabajador);
END;
$function$;

-- [fn_m01_desasignar_supervisor] fuente: m01_r0d_entradas_protegidas_propuesta.sql
CREATE FUNCTION public.fn_m01_desasignar_supervisor(
    p_uuid_usuario uuid,
    p_id_tienda bigint
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_uuid_usuario IS NULL
       OR public.fn_config_tienda_puede_escribir(p_id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'No autorizado para esta asignacion' USING ERRCODE = '42501';
    END IF;
    RETURN public.fn_desasignar_supervisor(p_uuid_usuario, p_id_tienda);
END;
$function$;

-- [fn_m01_asignar_jefe_cocina] fuente: m01_r0d_entradas_protegidas_propuesta.sql
CREATE FUNCTION public.fn_m01_asignar_jefe_cocina(
    p_uuid uuid,
    p_id_cocina bigint,
    p_id_trabajador bigint DEFAULT NULL,
    p_es_jefe boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_uuid IS NULL
       OR public.fn_config_tienda_puede_escribir(
           public.fn_m01_personal_tienda_de_cocina(p_id_cocina)) IS DISTINCT FROM true
       OR (p_id_trabajador IS NOT NULL
           AND public.fn_m01_personal_tienda_de_trabajador(p_id_trabajador)
               IS DISTINCT FROM public.fn_m01_personal_tienda_de_cocina(p_id_cocina)) THEN
        RAISE EXCEPTION 'No autorizado para esta asignacion' USING ERRCODE = '42501';
    END IF;
    RETURN public.fn_asignar_jefe_cocina(p_uuid, p_id_cocina, p_id_trabajador, p_es_jefe);
END;
$function$;

-- [fn_m01_crear_tpv] fuente: m01_r0d_entradas_protegidas_propuesta.sql
CREATE FUNCTION public.fn_m01_crear_tpv(
    p_id_tienda bigint,
    p_id_almacen bigint,
    p_denominacion character varying,
    p_configuracion jsonb DEFAULT NULL,
    p_vendedores_data jsonb[] DEFAULT NULL,
    p_dispositivos_data jsonb[] DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR public.fn_config_tienda_puede_escribir(p_id_tienda) IS DISTINCT FROM true
       OR (p_id_almacen IS NOT NULL
           AND public.fn_m01_personal_tienda_de_almacen(p_id_almacen) IS DISTINCT FROM p_id_tienda) THEN
        RAISE EXCEPTION 'No autorizado para crear este TPV' USING ERRCODE = '42501';
    END IF;
    RETURN public.crear_tpv_completo(
        p_id_tienda, p_id_almacen, p_denominacion,
        p_configuracion, p_vendedores_data, p_dispositivos_data,
        auth.uid()
    );
END;
$function$;

-- [fn_m01_crear_gerente] fuente: m01_r0d_entradas_protegidas_propuesta.sql
CREATE FUNCTION public.fn_m01_crear_gerente(
    p_email text,
    p_nombres text,
    p_apellidos text,
    p_id_tienda bigint
)
RETURNS TABLE(
    gerente_id bigint, trabajador_id bigint, uuid uuid, email text,
    nombres text, apellidos text, id_tienda bigint, created_at timestamp with time zone
)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR public.fn_config_tienda_puede_escribir(p_id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'No autorizado para crear este gerente' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY
    SELECT * FROM public.create_gerente_from_email(p_email, p_nombres, p_apellidos, p_id_tienda);
END;
$function$;

-- [fn_m01_leer_idempotencia] fuente: m01_r08_idempotencia_aislamiento_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_leer_idempotencia(p_client_uuid uuid)
RETURNS TABLE (
    client_uuid uuid,
    tipo text,
    id_operacion bigint,
    m01_id_tienda bigint
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog
AS $function$
    SELECT i.client_uuid, i.tipo, i.id_operacion, i.m01_id_tienda
    FROM public.app_dat_operacion_offline_idempotencia i
    WHERE i.client_uuid = p_client_uuid
      AND i.uuid_usuario = auth.uid();
$function$;

-- [fn_m01_puede_operar_tienda] fuente: m01_r0i_anotaciones_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_puede_operar_tienda(p_store bigint, p_tpv bigint)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
    SELECT public.fn_config_tienda_puede_escribir(p_store) IS TRUE
        OR EXISTS (
            SELECT 1
            FROM public.app_dat_vendedor s
            JOIN public.app_dat_trabajadores w ON w.id = s.id_trabajador
            WHERE s.uuid = auth.uid()
              AND w.uuid = auth.uid()
              AND w.deleted_at IS NULL
              AND w.id_tienda = p_store
              AND (p_tpv IS NULL OR s.id_tpv = p_tpv)
        );
$function$;

-- [fn_m01_operaciones_puede_operar] fuente: m01_r0e_operaciones_tienda_idempotencia_propuesta.sql
CREATE FUNCTION public.fn_m01_operaciones_puede_operar(
    p_id_tienda bigint
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
    SELECT p_id_tienda IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND (
           public.fn_config_tienda_puede_escribir(p_id_tienda)
           OR EXISTS (
               SELECT 1 FROM public.app_dat_vendedor v
               JOIN public.app_dat_tpv t ON t.id = v.id_tpv
               WHERE v.uuid = auth.uid() AND t.id_tienda = p_id_tienda
           )
           OR EXISTS (
               SELECT 1 FROM public.app_dat_almacenero a
               JOIN public.app_dat_almacen al ON al.id = a.id_almacen
               WHERE a.uuid = auth.uid() AND al.id_tienda = p_id_tienda
                 AND al.deleted_at IS NULL
           )
           OR EXISTS (
               SELECT 1 FROM public.app_dat_jefe_cocina j
               JOIN public.app_dat_cocina c ON c.id = j.id_cocina
               WHERE j.uuid = auth.uid() AND c.id_tienda = p_id_tienda
                 AND c.deleted_at IS NULL
           )
       );
$function$;

-- [fn_m01_marcar_cierre_solicitado] fuente: m01_r0i_anotaciones_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_marcar_cierre_solicitado(
    p_client_uuid uuid,
    p_id_turno bigint,
    p_fecha timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
    v_estado integer;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_turno IS NULL OR p_fecha IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1, 'id_turno', p_id_turno, 'fecha', p_fecha
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'cierre_solicitado'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_turno THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT t.id_tienda, ct.id_tpv, ct.estado
    INTO v_store, v_tpv, v_estado
    FROM public.app_dat_caja_turno ct
    JOIN public.app_dat_tpv t ON t.id = ct.id_tpv
    WHERE ct.id = p_id_turno
    FOR UPDATE OF ct;
    IF NOT FOUND OR v_store IS NULL OR v_estado IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_caja_turno
    SET cierre_solicitado_at = p_fecha
    WHERE id = p_id_turno AND estado = 1 AND cierre_solicitado_at IS NULL;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_turno, 'cierre_solicitado', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_limpiar_marcador_cierre] fuente: m01_r0i_anotaciones_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_limpiar_marcador_cierre(
    p_client_uuid uuid,
    p_id_turno bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
    v_estado integer;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_turno IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object('version', 1, 'id_turno', p_id_turno);
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'limpiar_cierre'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_turno THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT t.id_tienda, ct.id_tpv, ct.estado
    INTO v_store, v_tpv, v_estado
    FROM public.app_dat_caja_turno ct
    JOIN public.app_dat_tpv t ON t.id = ct.id_tpv
    WHERE ct.id = p_id_turno
    FOR UPDATE OF ct;
    IF NOT FOUND OR v_store IS NULL OR v_estado IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_caja_turno
    SET fecha_cierre = NULL, cierre_solicitado_at = NULL
    WHERE id = p_id_turno AND estado = 1;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_turno, 'limpiar_cierre', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_marcar_venta_cxc] fuente: m01_r0i_anotaciones_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_marcar_venta_cxc(
    p_client_uuid uuid,
    p_id_operacion bigint,
    p_id_cliente_cxc bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1, 'id_operacion', p_id_operacion, 'id_cliente_cxc', p_id_cliente_cxc
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'venta_cxc'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT o.id_tienda, ov.id_tpv
    INTO v_store, v_tpv
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta ov ON ov.id_operacion = o.id
    WHERE o.id = p_id_operacion
    FOR UPDATE OF ov;
    IF NOT FOUND OR v_store IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_operacion_venta
    SET es_pagada = false,
        id_cliente_cxc = COALESCE(p_id_cliente_cxc, id_cliente_cxc)
    WHERE id_operacion = p_id_operacion;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'venta_cxc', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_adjuntar_foto_operacion] fuente: m01_r0i_anotaciones_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_adjuntar_foto_operacion(
    p_client_uuid uuid,
    p_id_operacion bigint,
    p_url text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL
       OR p_url IS NULL OR btrim(p_url) = '' OR length(p_url) > 2000 THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1, 'id_operacion', p_id_operacion, 'url', p_url
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'foto_operacion'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT o.id_tienda, ov.id_tpv
    INTO v_store, v_tpv
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta ov ON ov.id_operacion = o.id
    WHERE o.id = p_id_operacion
    FOR UPDATE OF ov;
    IF NOT FOUND OR v_store IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_operacion_venta
    SET foto_operacion_url = p_url
    WHERE id_operacion = p_id_operacion;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'foto_operacion', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_quitar_foto_operacion] fuente: m01_r0i_foto_sms_notificaciones_propuesta.sql
CREATE FUNCTION public.fn_m01_quitar_foto_operacion(
    p_client_uuid uuid,
    p_id_operacion bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object('version', 1, 'id_operacion', p_id_operacion);
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'quitar_foto'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT o.id_tienda, ov.id_tpv INTO v_store, v_tpv
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta ov ON ov.id_operacion = o.id
    WHERE o.id = p_id_operacion
    FOR UPDATE OF ov;
    IF NOT FOUND OR v_store IS NULL
       OR public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_operacion_venta
       SET foto_operacion_url = NULL
     WHERE id_operacion = p_id_operacion;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'quitar_foto', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_actualizar_cliente_venta] fuente: m01_r0i_anotaciones_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_actualizar_cliente_venta(
    p_client_uuid uuid,
    p_id_operacion bigint,
    p_nombre text,
    p_telefono text,
    p_actualizar_telefono boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
    v_cliente bigint;
    v_cxc bigint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1,
        'id_operacion', p_id_operacion,
        'nombre', p_nombre,
        'telefono', p_telefono,
        'actualizar_telefono', p_actualizar_telefono
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'cliente_venta'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT o.id_tienda, ov.id_tpv, ov.id_cliente, ov.id_cliente_cxc
    INTO v_store, v_tpv, v_cliente, v_cxc
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta ov ON ov.id_operacion = o.id
    WHERE o.id = p_id_operacion;
    IF NOT FOUND OR v_store IS NULL OR v_cliente IS NULL OR v_cxc IS NOT NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_clientes
    SET nombre_completo = CASE
            WHEN p_nombre IS NULL OR btrim(p_nombre) = '' THEN nombre_completo
            ELSE btrim(p_nombre)
        END,
        telefono = CASE
            WHEN p_actualizar_telefono IS TRUE THEN NULLIF(btrim(p_telefono), '')
            ELSE telefono
        END
    WHERE id = v_cliente;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'cliente_venta', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_limpiar_pago_sms] fuente: m01_r0i_foto_sms_notificaciones_propuesta.sql
CREATE FUNCTION public.fn_m01_limpiar_pago_sms(
    p_client_uuid uuid,
    p_id_operacion bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object('version', 1, 'id_operacion', p_id_operacion);
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'limpiar_pago_sms'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT o.id_tienda, ov.id_tpv INTO v_store, v_tpv
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta ov ON ov.id_operacion = o.id
    WHERE o.id = p_id_operacion
    FOR UPDATE OF ov;
    IF NOT FOUND OR v_store IS NULL
       OR public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_operacion_venta
       SET pago_sms_json = NULL
     WHERE id_operacion = p_id_operacion;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'limpiar_pago_sms', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_reactivar_notificaciones_venta] fuente: m01_r0i_foto_sms_notificaciones_propuesta.sql
CREATE FUNCTION public.fn_m01_reactivar_notificaciones_venta(
    p_client_uuid uuid,
    p_orden_ids jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_count integer := 0;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL
       OR jsonb_typeof(p_orden_ids) <> 'array'
       OR jsonb_array_length(p_orden_ids) = 0
       OR jsonb_array_length(p_orden_ids) > 50 THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object('version', 1, 'ordenes', p_orden_ids);
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'reactivar_notificacion'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true, 'count', 0);
    END IF;
    UPDATE public.app_dat_notificaciones n
       SET leida = false, leida_at = NULL
     WHERE n.user_id = v_actor
       AND n.tipo = 'venta'
       AND n.data->>'orden_id' IN (
           SELECT e.value #>> '{}' FROM jsonb_array_elements(p_orden_ids) e
       );
    GET DIAGNOSTICS v_count = ROW_COUNT;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, v_count, 'reactivar_notificacion', v_actor, v_request, 0);
    RETURN jsonb_build_object('success', true, 'idempotent', false, 'count', v_count);
END;
$function$;

-- [fn_m01_eliminar_notificacion] fuente: m01_r0i_foto_sms_notificaciones_propuesta.sql
CREATE FUNCTION public.fn_m01_eliminar_notificacion(
    p_client_uuid uuid,
    p_id_notificacion bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_notificacion IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object('version', 1, 'id', p_id_notificacion);
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'eliminar_notificacion'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_notificacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    DELETE FROM public.app_dat_notificaciones
     WHERE id = p_id_notificacion AND user_id = v_actor;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_notificacion, 'eliminar_notificacion', v_actor, v_request, 0);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_aplicar_descuento_manual] fuente: m01_r0i_descuento_pago_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_aplicar_descuento_manual(
    p_client_uuid uuid,
    p_id_operacion bigint,
    p_tipo_descuento integer,
    p_valor_descuento numeric
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
    v_seller bigint;
    v_cliente bigint;
    v_base numeric;
    v_desc numeric;
    v_final numeric;
    v_pago record;
    v_moneda text;
    v_tasa numeric;
    v_equiv numeric;
    v_equiv_nuevo numeric;
    v_monto_nativo numeric;
    v_base_nativo numeric;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL
       OR p_tipo_descuento NOT IN (1, 2) OR p_valor_descuento IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1,
        'id_operacion', p_id_operacion,
        'tipo_descuento', p_tipo_descuento,
        'valor_descuento', p_valor_descuento
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'descuento_manual'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        SELECT COALESCE(ov.precio_con_descuento_total, ov.importe_total)
        INTO v_final
        FROM public.app_dat_operacion_venta ov
        WHERE ov.id_operacion = p_id_operacion;
        RETURN jsonb_build_object(
            'success', true, 'idempotent', true,
            'precio_final', v_final
        );
    END IF;

    SELECT o.id_tienda, ov.id_tpv, ov.id_cliente,
           COALESCE(ov.precio_con_descuento_total, ov.importe_total)
    INTO v_store, v_tpv, v_cliente, v_base
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta ov ON ov.id_operacion = o.id
    WHERE o.id = p_id_operacion
    FOR UPDATE OF ov;
    IF NOT FOUND OR v_store IS NULL OR v_tpv IS NULL OR v_base IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    SELECT s.id INTO v_seller
    FROM public.app_dat_vendedor s
    JOIN public.app_dat_trabajadores w ON w.id = s.id_trabajador
    WHERE s.uuid = v_actor AND s.id_tpv = v_tpv
      AND w.uuid = v_actor AND w.deleted_at IS NULL
      AND w.id_tienda = v_store;
    IF v_seller IS NULL
       AND public.fn_config_tienda_puede_escribir(v_store) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF v_seller IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;

    v_desc := CASE
        WHEN p_tipo_descuento = 1 THEN v_base * (p_valor_descuento / 100)
        ELSE p_valor_descuento
    END;
    IF v_desc < 0 THEN
        v_desc := 0;
    END IF;
    v_final := GREATEST(v_base - v_desc, 0);

    INSERT INTO public.app_dat_descuentos_vendedor (
        id_vendedor, uuid_usuario, id_operacion, monto_real, monto_descontado,
        tipo_descuento, valor_descuento, id_cliente, id_producto
    ) VALUES (
        v_seller, v_actor, p_id_operacion, v_base, v_desc,
        p_tipo_descuento, p_valor_descuento, v_cliente, NULL
    );
    UPDATE public.app_dat_operacion_venta
    SET precio_con_descuento_total = v_final
    WHERE id_operacion = p_id_operacion;

    SELECT pv.id, pv.monto, pv.moneda, pv.tasa_cambio, pv.tasa_usd, pv.monto_cup_equivalente
    INTO v_pago
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = p_id_operacion
    ORDER BY CASE
        WHEN upper(btrim(COALESCE(pv.moneda, 'CUP'))) = 'CUP' THEN pv.monto
        ELSE COALESCE(pv.monto_cup_equivalente, 0)
    END DESC, pv.id
    LIMIT 1
    FOR UPDATE;
    IF FOUND THEN
        v_moneda := upper(btrim(COALESCE(v_pago.moneda, 'CUP')));
        v_tasa := COALESCE(NULLIF(v_pago.tasa_cambio, 0), NULLIF(v_pago.tasa_usd, 0), 0);
        v_equiv := CASE
            WHEN v_moneda = 'CUP' THEN v_pago.monto
            ELSE COALESCE(v_pago.monto_cup_equivalente, 0)
        END;
        v_equiv_nuevo := GREATEST(v_equiv - v_desc, 0);
        IF v_moneda = 'CUP' THEN
            v_monto_nativo := v_equiv_nuevo;
            v_base_nativo := v_base;
        ELSIF v_tasa <= 0 THEN
            v_monto_nativo := v_pago.monto;
            v_base_nativo := v_base;
        ELSE
            v_monto_nativo := v_equiv_nuevo / v_tasa;
            v_base_nativo := v_base / v_tasa;
        END IF;
        UPDATE public.app_dat_pago_venta
        SET monto = v_monto_nativo,
            importe_sin_descuento = v_base_nativo,
            monto_cup_equivalente = v_equiv_nuevo
        WHERE id = v_pago.id;
    END IF;

    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'descuento_manual', v_actor, v_request, v_store);
    RETURN jsonb_build_object(
        'success', true, 'idempotent', false,
        'monto_base', v_base,
        'monto_descontado', v_desc,
        'precio_final', v_final
    );
END;
$function$;

-- [fn_m01_mover_pago_venta] fuente: m01_r0i_descuento_pago_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_mover_pago_venta(
    p_client_uuid uuid,
    p_id_operacion bigint,
    p_id_medio_origen bigint,
    p_id_medio_destino bigint,
    p_monto numeric,
    p_moneda text DEFAULT NULL,
    p_tasa numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
    v_src record;
    v_dst record;
    v_moneda text;
    v_tasa numeric;
    v_base numeric;
    v_nuevo numeric;
    v_tipo smallint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL
       OR p_id_medio_origen IS NULL OR p_id_medio_destino IS NULL
       OR p_monto IS NULL OR p_monto <= 0
       OR p_id_medio_origen = p_id_medio_destino THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1,
        'id_operacion', p_id_operacion,
        'medio_origen', p_id_medio_origen,
        'medio_destino', p_id_medio_destino,
        'monto', p_monto,
        'moneda', upper(btrim(COALESCE(p_moneda, ''))),
        'tasa', p_tasa
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'mover_pago'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object(
            'success', true, 'idempotent', true, 'moved_amount', p_monto
        );
    END IF;

    SELECT o.id_tienda, ov.id_tpv
    INTO v_store, v_tpv
    FROM public.app_dat_operaciones o
    JOIN public.app_dat_operacion_venta ov ON ov.id_operacion = o.id
    WHERE o.id = p_id_operacion
    FOR SHARE OF o, ov;
    IF NOT FOUND OR v_store IS NULL OR v_tpv IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_config_tienda_puede_escribir(v_store) IS DISTINCT FROM true
       AND NOT EXISTS (
            SELECT 1
            FROM public.app_dat_vendedor s
            JOIN public.app_dat_trabajadores w ON w.id = s.id_trabajador
            WHERE s.uuid = v_actor AND s.id_tpv = v_tpv
              AND w.uuid = v_actor AND w.deleted_at IS NULL
              AND w.id_tienda = v_store
       ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;

    SELECT pv.id, pv.monto, pv.moneda, pv.tasa_cambio, pv.tasa_usd, pv.monto_cup_equivalente
    INTO v_src
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = p_id_operacion
      AND pv.id_medio_pago = p_id_medio_origen
      AND (p_moneda IS NULL OR upper(btrim(COALESCE(pv.moneda, 'CUP'))) = upper(btrim(p_moneda)))
    ORDER BY pv.id
    LIMIT 1
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'message', 'El pago origen no fue encontrado');
    END IF;
    IF p_monto > v_src.monto THEN
        RETURN jsonb_build_object(
            'success', false,
            'message', 'El monto a mover no puede ser mayor al saldo del método origen'
        );
    END IF;
    v_moneda := upper(btrim(COALESCE(v_src.moneda, 'CUP')));
    v_tasa := CASE
        WHEN v_moneda = 'CUP' THEN 1
        ELSE COALESCE(NULLIF(v_src.tasa_cambio, 0), NULLIF(v_src.tasa_usd, 0), 0)
    END;
    IF v_tasa <= 0 THEN
        RETURN jsonb_build_object('success', false, 'message', 'El pago origen no tiene una tasa válida');
    END IF;
    IF p_tasa IS NOT NULL AND v_moneda <> 'CUP' AND v_tasa IS DISTINCT FROM p_tasa THEN
        RETURN jsonb_build_object('success', false, 'message', 'El pago origen no fue encontrado');
    END IF;
    v_base := p_monto * v_tasa;
    v_nuevo := v_src.monto - p_monto;
    IF v_nuevo <= 0.0001 THEN
        DELETE FROM public.app_dat_pago_venta WHERE id = v_src.id;
    ELSE
        UPDATE public.app_dat_pago_venta
        SET monto = v_nuevo,
            monto_cup_equivalente = GREATEST(COALESCE(v_src.monto_cup_equivalente, v_src.monto * v_tasa) - v_base, 0)
        WHERE id = v_src.id;
    END IF;

    SELECT pv.id, pv.monto, pv.monto_cup_equivalente
    INTO v_dst
    FROM public.app_dat_pago_venta pv
    WHERE pv.id_operacion_venta = p_id_operacion
      AND pv.id_medio_pago = p_id_medio_destino
      AND upper(btrim(COALESCE(pv.moneda, 'CUP'))) = v_moneda
      AND (
          v_moneda = 'CUP'
          OR COALESCE(NULLIF(pv.tasa_cambio, 0), NULLIF(pv.tasa_usd, 0), 0) = v_tasa
      )
    ORDER BY pv.id
    LIMIT 1
    FOR UPDATE;
    IF FOUND THEN
        UPDATE public.app_dat_pago_venta
        SET monto = v_dst.monto + p_monto,
            monto_cup_equivalente = COALESCE(v_dst.monto_cup_equivalente, 0) + v_base
        WHERE id = v_dst.id;
    ELSE
        v_tipo := CASE WHEN p_id_medio_destino = 1 THEN 1 ELSE 2 END;
        INSERT INTO public.app_dat_pago_venta (
            id_operacion_venta, id_medio_pago, monto, moneda, tasa_cambio, tasa_usd,
            monto_cup_equivalente, tipo_pago, referencia_pago, creado_por
        ) VALUES (
            p_id_operacion, p_id_medio_destino, p_monto, v_moneda, v_tasa,
            CASE WHEN v_moneda = 'USD' THEN v_tasa ELSE NULL END,
            v_base, v_tipo, 'Ajuste Inventtia Caja', v_actor
        );
    END IF;

    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'mover_pago', v_actor, v_request, v_store);
    RETURN jsonb_build_object(
        'success', true, 'idempotent', false,
        'source_amount', v_src.monto,
        'new_source_amount', GREATEST(v_nuevo, 0),
        'moved_amount', p_monto
    );
END;
$function$;

-- [fn_m01_actualizar_config_tienda] fuente: m01_r0i_config_tienda_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_actualizar_config_tienda(
    p_client_uuid uuid,
    p_id_tienda bigint,
    p_campo text,
    p_valor jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_bool boolean;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_tienda IS NULL
       OR p_campo IS NULL OR p_valor IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF p_campo NOT IN (
        'modo_restaurante',
        'guardar_impresora_por_defecto',
        'autocompletar_cantidad_real_conteo',
        'tickets_a_imprimir',
        'copias_por_ticket'
    ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF p_campo IN (
        'modo_restaurante',
        'guardar_impresora_por_defecto',
        'autocompletar_cantidad_real_conteo'
    ) THEN
        IF jsonb_typeof(p_valor) <> 'boolean' THEN
            RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
        END IF;
        v_bool := (p_valor #>> '{}')::boolean;
    ELSIF p_campo = 'tickets_a_imprimir' THEN
        IF jsonb_typeof(p_valor) <> 'array'
           OR jsonb_array_length(p_valor) > 20
           OR EXISTS (
                SELECT 1 FROM jsonb_array_elements(p_valor) e
                WHERE jsonb_typeof(e.value) <> 'string'
                   OR length(e.value #>> '{}') = 0
                   OR length(e.value #>> '{}') > 40
           ) THEN
            RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
        END IF;
    ELSE
        IF jsonb_typeof(p_valor) <> 'object'
           OR (SELECT count(*) FROM jsonb_object_keys(p_valor)) > 20
           OR EXISTS (
                SELECT 1 FROM jsonb_each(p_valor) e
                WHERE length(e.key) = 0
                   OR length(e.key) > 40
                   OR jsonb_typeof(e.value) <> 'number'
                   OR (e.value #>> '{}')::numeric < 0
                   OR (e.value #>> '{}')::numeric > 20
                   OR (e.value #>> '{}')::numeric <> trunc((e.value #>> '{}')::numeric)
           ) THEN
            RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
        END IF;
    END IF;

    v_request := jsonb_build_object(
        'version', 1, 'campo', p_campo, 'valor', p_valor
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'config_tienda'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS DISTINCT FROM p_id_tienda THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;

    IF public.fn_config_tienda_puede_escribir(p_id_tienda) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;

    IF p_campo = 'modo_restaurante' THEN
        INSERT INTO public.app_dat_configuracion_tienda (id_tienda, modo_restaurante)
        SELECT p_id_tienda, v_bool
        WHERE NOT EXISTS (
            SELECT 1 FROM public.app_dat_configuracion_tienda
            WHERE id_tienda = p_id_tienda
        );
        UPDATE public.app_dat_configuracion_tienda
        SET modo_restaurante = v_bool, updated_at = now()
        WHERE id_tienda = p_id_tienda;
    ELSIF p_campo = 'guardar_impresora_por_defecto' THEN
        INSERT INTO public.app_dat_configuracion_tienda (id_tienda, guardar_impresora_por_defecto)
        SELECT p_id_tienda, v_bool
        WHERE NOT EXISTS (
            SELECT 1 FROM public.app_dat_configuracion_tienda
            WHERE id_tienda = p_id_tienda
        );
        UPDATE public.app_dat_configuracion_tienda
        SET guardar_impresora_por_defecto = v_bool, updated_at = now()
        WHERE id_tienda = p_id_tienda;
    ELSIF p_campo = 'autocompletar_cantidad_real_conteo' THEN
        INSERT INTO public.app_dat_configuracion_tienda (id_tienda, autocompletar_cantidad_real_conteo)
        SELECT p_id_tienda, v_bool
        WHERE NOT EXISTS (
            SELECT 1 FROM public.app_dat_configuracion_tienda
            WHERE id_tienda = p_id_tienda
        );
        UPDATE public.app_dat_configuracion_tienda
        SET autocompletar_cantidad_real_conteo = v_bool, updated_at = now()
        WHERE id_tienda = p_id_tienda;
    ELSIF p_campo = 'tickets_a_imprimir' THEN
        INSERT INTO public.app_dat_configuracion_tienda (id_tienda, tickets_a_imprimir)
        SELECT p_id_tienda, p_valor
        WHERE NOT EXISTS (
            SELECT 1 FROM public.app_dat_configuracion_tienda
            WHERE id_tienda = p_id_tienda
        );
        UPDATE public.app_dat_configuracion_tienda
        SET tickets_a_imprimir = p_valor, updated_at = now()
        WHERE id_tienda = p_id_tienda;
    ELSE
        INSERT INTO public.app_dat_configuracion_tienda (id_tienda, copias_por_ticket)
        SELECT p_id_tienda, p_valor
        WHERE NOT EXISTS (
            SELECT 1 FROM public.app_dat_configuracion_tienda
            WHERE id_tienda = p_id_tienda
        );
        UPDATE public.app_dat_configuracion_tienda
        SET copias_por_ticket = p_valor, updated_at = now()
        WHERE id_tienda = p_id_tienda;
    END IF;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_tienda, 'config_tienda', v_actor, v_request, p_id_tienda);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_recibir_operacion_turno] fuente: m01_r0i_turno_personal_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_recibir_operacion_turno(
    p_client_uuid uuid,
    p_id_operacion bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
    v_apertura timestamptz;
    v_op_store bigint;
    v_creada timestamptz;
    v_estado integer;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_operacion IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object('version', 1, 'id_operacion', p_id_operacion);
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'recibir_operacion'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_operacion THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;

    SELECT t.id_tienda, ct.id_tpv, ct.fecha_apertura
    INTO v_store, v_tpv, v_apertura
    FROM public.app_dat_caja_turno ct
    JOIN public.app_dat_tpv t ON t.id = ct.id_tpv
    WHERE ct.estado = 1
      AND public.fn_m01_puede_operar_tienda(t.id_tienda, ct.id_tpv)
    ORDER BY ct.fecha_apertura DESC NULLS LAST
    LIMIT 1;
    IF NOT FOUND OR v_store IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;

    SELECT o.id_tienda, o.created_at INTO v_op_store, v_creada
    FROM public.app_dat_operaciones o
    WHERE o.id = p_id_operacion
    FOR UPDATE;
    IF NOT FOUND OR v_op_store IS DISTINCT FROM v_store OR v_creada IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF v_creada >= v_apertura THEN
        RETURN jsonb_build_object(
            'success', false,
            'message', 'La operación no es anterior al turno'
        );
    END IF;
    SELECT e.estado INTO v_estado
    FROM public.app_dat_estado_operacion e
    WHERE e.id_operacion = p_id_operacion
    ORDER BY e.id DESC
    LIMIT 1;
    IF v_estado IS NOT NULL AND v_estado IS DISTINCT FROM 1 THEN
        RETURN jsonb_build_object(
            'success', false,
            'message', 'La operación ya no está pendiente'
        );
    END IF;
    UPDATE public.app_dat_operaciones
    SET created_at = now()
    WHERE id = p_id_operacion;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_operacion, 'recibir_operacion', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_registrar_trabajador_turno] fuente: m01_r0i_turno_personal_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_registrar_trabajador_turno(
    p_client_uuid uuid,
    p_id_turno bigint,
    p_ids jsonb,
    p_hora timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_turno IS NULL
       OR p_hora IS NULL OR jsonb_typeof(p_ids) <> 'array' THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1, 'id_turno', p_id_turno, 'ids', p_ids, 'hora', p_hora
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'trabajador_turno'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_turno THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT t.id_tienda, ct.id_tpv INTO v_store, v_tpv
    FROM public.app_dat_caja_turno ct
    JOIN public.app_dat_tpv t ON t.id = ct.id_tpv
    WHERE ct.id = p_id_turno
    FOR SHARE OF ct;
    IF NOT FOUND OR v_store IS NULL
       OR public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    INSERT INTO public.app_dat_turno_trabajadores (id_turno, id_trabajador, hora_entrada)
    SELECT p_id_turno, w.id, p_hora
    FROM jsonb_array_elements(p_ids) e
    JOIN public.app_dat_trabajadores w ON w.id = (e.value #>> '{}')::bigint
    WHERE w.id_tienda = v_store
      AND w.deleted_at IS NULL
      AND NOT EXISTS (
          SELECT 1 FROM public.app_dat_turno_trabajadores x
          WHERE x.id_turno = p_id_turno AND x.id_trabajador = w.id
      );
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_turno, 'trabajador_turno', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_registrar_salida_trabajador] fuente: m01_r0i_turno_personal_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_registrar_salida_trabajador(
    p_client_uuid uuid,
    p_id_registro bigint,
    p_hora timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_registro IS NULL OR p_hora IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1, 'id_registro', p_id_registro, 'hora', p_hora
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'salida_trabajador'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_registro THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT t.id_tienda, ct.id_tpv
    INTO v_store, v_tpv
    FROM public.app_dat_turno_trabajadores r
    JOIN public.app_dat_caja_turno ct ON ct.id = r.id_turno
    JOIN public.app_dat_tpv t ON t.id = ct.id_tpv
    WHERE r.id = p_id_registro
    FOR UPDATE OF r;
    IF NOT FOUND OR v_store IS NULL
       OR public.fn_m01_puede_operar_tienda(v_store, v_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_turno_trabajadores
    SET hora_salida = p_hora
    WHERE id = p_id_registro AND hora_salida IS NULL;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_registro, 'salida_trabajador', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_registrar_cambio_precio] fuente: m01_r0i_turno_personal_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_registrar_cambio_precio(
    p_client_uuid uuid,
    p_id_producto bigint,
    p_id_variante bigint,
    p_precio_anterior numeric,
    p_precio_nuevo numeric,
    p_motivo text,
    p_id_tpv bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_producto IS NULL
       OR p_id_tpv IS NULL OR p_precio_anterior IS NULL OR p_precio_nuevo IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF p_precio_anterior = p_precio_nuevo THEN
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    v_request := jsonb_build_object(
        'version', 1,
        'id_producto', p_id_producto,
        'id_variante', p_id_variante,
        'precio_anterior', p_precio_anterior,
        'precio_nuevo', p_precio_nuevo,
        'motivo', p_motivo,
        'id_tpv', p_id_tpv
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'cambio_precio'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object('success', true, 'idempotent', true);
    END IF;
    SELECT t.id_tienda INTO v_store
    FROM public.app_dat_tpv t
    WHERE t.id = p_id_tpv;
    IF NOT FOUND OR v_store IS NULL
       OR public.fn_m01_puede_operar_tienda(v_store, p_id_tpv) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    INSERT INTO public.app_dat_cambio_precio (
        id_producto, id_variante, id_usuario, id_tpv,
        precio_anterior, precio_nuevo, motivo, monto_descontado
    ) VALUES (
        p_id_producto, p_id_variante, v_actor, p_id_tpv,
        p_precio_anterior, p_precio_nuevo, p_motivo,
        p_precio_anterior - p_precio_nuevo
    );
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_producto, 'cambio_precio', v_actor, v_request, v_store);
    RETURN jsonb_build_object('success', true, 'idempotent', false);
END;
$function$;

-- [fn_m01_cerrar_turno_residual] fuente: m01_r0i_caja_cocina_propuesta.sql
CREATE OR REPLACE FUNCTION public.fn_m01_cerrar_turno_residual(
    p_client_uuid uuid,
    p_id_turno bigint,
    p_observaciones text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request jsonb;
    v_existing public.app_dat_operacion_offline_idempotencia%ROWTYPE;
    v_store bigint;
    v_tpv bigint;
    v_estado integer;
    v_inventario boolean;
BEGIN
    IF v_actor IS NULL OR p_client_uuid IS NULL OR p_id_turno IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    v_request := jsonb_build_object(
        'version', 1,
        'id_turno', p_id_turno,
        'observaciones', p_observaciones
    );
    PERFORM pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 0));
    SELECT * INTO v_existing
    FROM public.app_dat_operacion_offline_idempotencia
    WHERE client_uuid = p_client_uuid
    FOR UPDATE;
    IF FOUND THEN
        IF v_existing.tipo IS DISTINCT FROM 'cierre_residual'
           OR v_existing.uuid_usuario IS DISTINCT FROM v_actor
           OR v_existing.m01_solicitud IS DISTINCT FROM v_request
           OR v_existing.m01_id_tienda IS NULL
           OR v_existing.id_operacion IS DISTINCT FROM p_id_turno THEN
            RAISE EXCEPTION 'Clave no verificable o solicitud no autorizada; requiere revision'
                USING ERRCODE = '42501';
        END IF;
        IF public.fn_config_tienda_puede_escribir(v_existing.m01_id_tienda) IS DISTINCT FROM true
           AND NOT EXISTS (
                SELECT 1
                FROM public.app_dat_vendedor s
                JOIN public.app_dat_trabajadores w ON w.id = s.id_trabajador
                WHERE s.uuid = v_actor AND w.uuid = v_actor
                  AND w.deleted_at IS NULL
                  AND w.id_tienda = v_existing.m01_id_tienda
           ) THEN
            RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
        END IF;
        RETURN jsonb_build_object(
            'status', 'success', 'idempotent', true,
            'message', 'Turno residual ya cerrado'
        );
    END IF;

    SELECT t.id_tienda, ct.estado, ct.maneja_inventario, ct.id_tpv
    INTO v_store, v_estado, v_inventario, v_tpv
    FROM public.app_dat_caja_turno ct
    JOIN public.app_dat_tpv t ON t.id = ct.id_tpv
    WHERE ct.id = p_id_turno
    FOR UPDATE OF ct;
    IF NOT FOUND OR v_store IS NULL THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF public.fn_config_tienda_puede_escribir(v_store) IS DISTINCT FROM true
       AND NOT EXISTS (
            SELECT 1
            FROM public.app_dat_vendedor s
            JOIN public.app_dat_trabajadores w ON w.id = s.id_trabajador
            WHERE s.uuid = v_actor AND s.id_tpv = v_tpv
              AND w.uuid = v_actor AND w.deleted_at IS NULL
              AND w.id_tienda = v_store
       ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    IF v_estado IS DISTINCT FROM 1 THEN
        RETURN jsonb_build_object(
            'status', 'success', 'idempotent', true,
            'message', 'El turno ya no estaba abierto'
        );
    END IF;
    IF v_inventario IS TRUE THEN
        RETURN jsonb_build_object(
            'status', 'error',
            'message', 'El turno maneja inventario; no se cierra como residual'
        );
    END IF;
    UPDATE public.app_dat_caja_turno
    SET estado = 2,
        fecha_cierre = now(),
        cerrado_por = v_actor,
        observaciones = COALESCE(
            p_observaciones,
            'Cierre de turno duplicado'
        )
    WHERE id = p_id_turno AND estado = 1;
    INSERT INTO public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud, m01_id_tienda)
    VALUES (p_client_uuid, p_id_turno, 'cierre_residual', v_actor, v_request, v_store);
    RETURN jsonb_build_object('status', 'success', 'idempotent', false);
END;
$function$;

-- [fn_m01_vincular_tienda_carnaval] fuente: m01_r0e_tienda_columnas_propuesta.sql
CREATE FUNCTION public.fn_m01_vincular_tienda_carnaval(
    p_id_tienda bigint,
    p_id_carnaval bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_id_tienda IS NULL OR p_id_carnaval IS NULL
       OR public.fn_is_superadmin_full_access() IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_tienda
       SET admin_carnaval = true, id_tienda_carnaval = p_id_carnaval
     WHERE id = p_id_tienda
       AND (admin_carnaval IS DISTINCT FROM true
            OR id_tienda_carnaval IS DISTINCT FROM p_id_carnaval);
    IF NOT FOUND AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_tienda WHERE id = p_id_tienda
    ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    RETURN jsonb_build_object('success', true);
END;
$function$;

-- [fn_m01_desvincular_tienda_carnaval] fuente: m01_r0e_tienda_columnas_propuesta.sql
CREATE FUNCTION public.fn_m01_desvincular_tienda_carnaval(p_id_tienda bigint)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_id_tienda IS NULL
       OR public.fn_is_superadmin_full_access() IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_tienda
       SET admin_carnaval = false, id_tienda_carnaval = NULL
     WHERE id = p_id_tienda
       AND (admin_carnaval IS DISTINCT FROM false OR id_tienda_carnaval IS NOT NULL);
    IF NOT FOUND AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_tienda WHERE id = p_id_tienda
    ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    RETURN jsonb_build_object('success', true);
END;
$function$;

-- [fn_m01_validar_tienda_catalogo] fuente: m01_r0e_tienda_columnas_propuesta.sql
CREATE FUNCTION public.fn_m01_validar_tienda_catalogo(
    p_id_tienda bigint,
    p_validada boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_id_tienda IS NULL OR p_validada IS NULL
       OR public.fn_is_superadmin_full_access() IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_tienda
       SET validada = p_validada
     WHERE id = p_id_tienda AND validada IS DISTINCT FROM p_validada;
    IF NOT FOUND AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_tienda WHERE id = p_id_tienda
    ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    RETURN jsonb_build_object('success', true);
END;
$function$;

-- [fn_m01_marcar_tienda_prueba] fuente: m01_r0e_tienda_columnas_propuesta.sql
CREATE FUNCTION public.fn_m01_marcar_tienda_prueba(
    p_id_tienda bigint,
    p_es_prueba boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_id_tienda IS NULL OR p_es_prueba IS NULL
       OR public.fn_is_superadmin_full_access() IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    UPDATE public.app_dat_tienda
       SET es_prueba = p_es_prueba
     WHERE id = p_id_tienda AND es_prueba IS DISTINCT FROM p_es_prueba;
    IF NOT FOUND AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_tienda WHERE id = p_id_tienda
    ) THEN
        RAISE EXCEPTION 'Solicitud no autorizada' USING ERRCODE = '42501';
    END IF;
    RETURN jsonb_build_object('success', true);
END;
$function$;

-- ============================================================================
-- GRANT/REVOKE de las funciones _m01 (espejo de newa). Ninguna afecta legacy.
-- ============================================================================
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_tienda_de_trabajador(bigint) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_tienda_de_almacen(bigint) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_tienda_de_cocina(bigint) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_tienda_para_vinculos(bigint, bigint) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_vendedor_id_tienda(bigint) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_es_recursos_humanos(bigint) TO anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_personal_exigir_reasignacion_vendedor(bigint, bigint) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_personal_reasignar_vendedor(bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_reasignar_vendedor(bigint, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_personal_vincular_usuario_trabajador(bigint, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_vincular_usuario_trabajador(bigint, uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_personal_desvincular_usuario_trabajador(bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_personal_desvincular_usuario_trabajador(bigint, bigint) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_editar_trabajador_basico(bigint, text, text, uuid) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_agregar_rol_trabajador(bigint, bigint, text, uuid, bigint, bigint, text, bigint, boolean) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_actualizar_datos_rol_trabajador(bigint, text, bigint, bigint, text, bigint, boolean) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_eliminar_rol_trabajador(bigint, text, bigint) TO anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_asignar_vendedor(uuid, bigint, bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_asignar_vendedor(uuid, bigint, bigint, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_desasignar_vendedor(uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_desasignar_vendedor(uuid, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_asignar_supervisor(uuid, bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_asignar_supervisor(uuid, bigint, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_desasignar_supervisor(uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_desasignar_supervisor(uuid, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_asignar_jefe_cocina(uuid, bigint, bigint, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_asignar_jefe_cocina(uuid, bigint, bigint, boolean) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_crear_tpv(bigint, bigint, character varying, jsonb, jsonb[], jsonb[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_crear_tpv(bigint, bigint, character varying, jsonb, jsonb[], jsonb[]) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_crear_gerente(text, text, text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_crear_gerente(text, text, text, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_leer_idempotencia(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_leer_idempotencia(uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_puede_operar_tienda(bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_puede_operar_tienda(bigint, bigint) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_m01_operaciones_puede_operar(bigint) TO anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_marcar_cierre_solicitado(uuid, bigint, timestamp with time zone) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_marcar_cierre_solicitado(uuid, bigint, timestamp with time zone) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_limpiar_marcador_cierre(uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_limpiar_marcador_cierre(uuid, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_marcar_venta_cxc(uuid, bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_marcar_venta_cxc(uuid, bigint, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_adjuntar_foto_operacion(uuid, bigint, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_adjuntar_foto_operacion(uuid, bigint, text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_quitar_foto_operacion(uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_quitar_foto_operacion(uuid, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_actualizar_cliente_venta(uuid, bigint, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_actualizar_cliente_venta(uuid, bigint, text, text, boolean) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_limpiar_pago_sms(uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_limpiar_pago_sms(uuid, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_reactivar_notificaciones_venta(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_reactivar_notificaciones_venta(uuid, jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_eliminar_notificacion(uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_eliminar_notificacion(uuid, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_aplicar_descuento_manual(uuid, bigint, integer, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_aplicar_descuento_manual(uuid, bigint, integer, numeric) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_mover_pago_venta(uuid, bigint, bigint, bigint, numeric, text, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_mover_pago_venta(uuid, bigint, bigint, bigint, numeric, text, numeric) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_actualizar_config_tienda(uuid, bigint, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_actualizar_config_tienda(uuid, bigint, text, jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_recibir_operacion_turno(uuid, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_recibir_operacion_turno(uuid, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_registrar_trabajador_turno(uuid, bigint, jsonb, timestamp with time zone) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_registrar_trabajador_turno(uuid, bigint, jsonb, timestamp with time zone) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_registrar_salida_trabajador(uuid, bigint, timestamp with time zone) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_registrar_salida_trabajador(uuid, bigint, timestamp with time zone) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_registrar_cambio_precio(uuid, bigint, bigint, numeric, numeric, text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_registrar_cambio_precio(uuid, bigint, bigint, numeric, numeric, text, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_cerrar_turno_residual(uuid, bigint, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_cerrar_turno_residual(uuid, bigint, text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_vincular_tienda_carnaval(bigint, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_vincular_tienda_carnaval(bigint, bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_desvincular_tienda_carnaval(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_desvincular_tienda_carnaval(bigint) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_validar_tienda_catalogo(bigint, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_validar_tienda_catalogo(bigint, boolean) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.fn_m01_marcar_tienda_prueba(bigint, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_m01_marcar_tienda_prueba(bigint, boolean) TO authenticated, service_role;

-- Verificacion: deben salir 45 funciones.
SELECT p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname='public' AND p.proname = ANY (ARRAY[
    'fn_m01_personal_tienda_de_trabajador',
    'fn_m01_personal_tienda_de_almacen',
    'fn_m01_personal_tienda_de_cocina',
    'fn_m01_personal_tienda_para_vinculos',
    'fn_m01_personal_vendedor_id_tienda',
    'fn_m01_personal_es_recursos_humanos',
    'fn_m01_personal_exigir_reasignacion_vendedor',
    'fn_m01_personal_reasignar_vendedor',
    'fn_m01_personal_vincular_usuario_trabajador',
    'fn_m01_personal_desvincular_usuario_trabajador',
    'fn_m01_editar_trabajador_basico',
    'fn_m01_agregar_rol_trabajador',
    'fn_m01_actualizar_datos_rol_trabajador',
    'fn_m01_eliminar_rol_trabajador',
    'fn_m01_asignar_vendedor',
    'fn_m01_desasignar_vendedor',
    'fn_m01_asignar_supervisor',
    'fn_m01_desasignar_supervisor',
    'fn_m01_asignar_jefe_cocina',
    'fn_m01_crear_tpv',
    'fn_m01_crear_gerente',
    'fn_m01_leer_idempotencia',
    'fn_m01_puede_operar_tienda',
    'fn_m01_operaciones_puede_operar',
    'fn_m01_marcar_cierre_solicitado',
    'fn_m01_limpiar_marcador_cierre',
    'fn_m01_marcar_venta_cxc',
    'fn_m01_adjuntar_foto_operacion',
    'fn_m01_quitar_foto_operacion',
    'fn_m01_actualizar_cliente_venta',
    'fn_m01_limpiar_pago_sms',
    'fn_m01_reactivar_notificaciones_venta',
    'fn_m01_eliminar_notificacion',
    'fn_m01_aplicar_descuento_manual',
    'fn_m01_mover_pago_venta',
    'fn_m01_actualizar_config_tienda',
    'fn_m01_recibir_operacion_turno',
    'fn_m01_registrar_trabajador_turno',
    'fn_m01_registrar_salida_trabajador',
    'fn_m01_registrar_cambio_precio',
    'fn_m01_cerrar_turno_residual',
    'fn_m01_vincular_tienda_carnaval',
    'fn_m01_desvincular_tienda_carnaval',
    'fn_m01_validar_tienda_catalogo',
    'fn_m01_marcar_tienda_prueba'
]::text[]) ORDER BY 1;

COMMIT;
