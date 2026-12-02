-- ============================================================================
-- fix_crear_tpv_completo_columna_configuracion.sql  —  NEWA y MAIN
--
-- Bug preexistente en AMBOS proyectos: crear_tpv_completo inserta la columna
-- "configuracion" en app_dat_tpv, que no existe en ninguno de los dos
-- esquemas -> el alta de TPV (directa o via fn_m01_crear_tpv) siempre caia en
-- su EXCEPTION handler con "column configuracion does not exist".
--
-- Correccion: se quita la columna del INSERT. El parametro "configuracion"
-- se conserva en la firma (jsonb, pasa a ser ignorado a nivel TPV; la
-- configuracion por dispositivo sigue yendo a app_dat_tpv_dispositivos
-- .configuracion, que si existe). Firma y nombres de parametros identicos:
-- no cambian grants ni llamadas nombradas existentes.
-- ============================================================================

BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '120s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';
    END IF;
    IF to_regprocedure('public.crear_tpv_completo(bigint,bigint,character varying,jsonb,jsonb[],jsonb[],uuid)') IS NULL THEN
        RAISE EXCEPTION 'crear_tpv_completo con la firma esperada no existe';
    END IF;
    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='app_dat_tpv'
          AND column_name='configuracion'
    ) THEN
        RAISE EXCEPTION 'app_dat_tpv.configuracion ya existe; este fix no aplica';
    END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.crear_tpv_completo(
    id_tienda_param bigint,
    id_almacen_param bigint,
    denominacion_tpv character varying,
    configuracion jsonb DEFAULT NULL::jsonb,
    vendedores_data jsonb[] DEFAULT NULL::jsonb[],
    dispositivos_data jsonb[] DEFAULT NULL::jsonb[],
    usuario_registrador uuid DEFAULT auth.uid()
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $function$
DECLARE
    nuevo_tpv_id bigint;
    item_json JSONB;
    resultado JSONB := '{}'::JSONB;
BEGIN
    -- Verificar que el usuario tenga permisos en la tienda
    PERFORM check_user_has_access_to_tienda(id_tienda_param);

    -- Verificar que el almacén pertenezca a la tienda
    IF NOT EXISTS (
        SELECT 1 FROM app_dat_almacen
        WHERE id = id_almacen_param AND id_tienda = id_tienda_param
    ) THEN
        RAISE EXCEPTION 'El almacén especificado no pertenece a la tienda';
    END IF;

    -- Insertar el TPV principal
    -- Enmienda: la columna app_dat_tpv.configuracion no existe en el esquema;
    -- el parametro configuracion queda aceptado pero no persistido a nivel TPV.
    INSERT INTO app_dat_tpv (
        id_tienda,
        id_almacen,
        denominacion,
        created_at
    ) VALUES (
        id_tienda_param,
        id_almacen_param,
        denominacion_tpv,
        NOW()
    ) RETURNING id INTO nuevo_tpv_id;

    resultado := jsonb_set(resultado, '{tpv_id}', to_jsonb(nuevo_tpv_id));

    -- Asignar vendedores si se proporcionan
    IF vendedores_data IS NOT NULL THEN
        FOR item_json IN SELECT * FROM unnest(vendedores_data)
        LOOP
            -- Verificar que el trabajador pertenezca a la tienda
            IF NOT EXISTS (
                SELECT 1 FROM app_dat_trabajadores
                WHERE id = (item_json->>'id_trabajador')::bigint
                AND id_tienda = id_tienda_param
            ) THEN
                CONTINUE; -- Saltar este vendedor si no cumple la validación
            END IF;

            -- Insertar o actualizar vendedor
            INSERT INTO app_dat_vendedor (
                uuid,
                id_tpv,
                id_trabajador,
                numero_confirmacion,
                created_at
            ) VALUES (
                (item_json->>'uuid')::uuid,
                nuevo_tpv_id,
                (item_json->>'id_trabajador')::bigint,
                item_json->>'numero_confirmacion',
                NOW()
            )
            ON CONFLICT (uuid) DO UPDATE
            SET
                id_tpv = nuevo_tpv_id,
                numero_confirmacion = EXCLUDED.numero_confirmacion;

            resultado := jsonb_set(resultado,
                                 ARRAY['vendedores_asignados', (item_json->>'uuid')],
                                 to_jsonb((item_json->>'id_trabajador')::bigint));
        END LOOP;
    END IF;

    -- Registrar dispositivos si se proporcionan
    IF dispositivos_data IS NOT NULL THEN
        FOR item_json IN SELECT * FROM unnest(dispositivos_data)
        LOOP
            INSERT INTO app_dat_tpv_dispositivos (
                id_tpv,
                tipo_dispositivo,
                identificador,
                configuracion,
                created_at
            ) VALUES (
                nuevo_tpv_id,
                (item_json->>'tipo_dispositivo')::smallint,
                item_json->>'identificador',
                item_json->'configuracion',
                NOW()
            );
        END LOOP;

        resultado := jsonb_set(resultado,
                             '{dispositivos_registrados}',
                             to_jsonb(jsonb_array_length(to_jsonb(dispositivos_data))));
    END IF;

    -- Retornar resultado con todos los IDs creados
    RETURN jsonb_build_object(
        'success', true,
        'message', 'TPV creado correctamente con todos sus elementos asociados',
        'data', resultado
    );
EXCEPTION
    WHEN OTHERS THEN
        RETURN jsonb_build_object(
            'success', false,
            'message', 'Error al crear TPV: ' || SQLERRM,
            'error_code', SQLSTATE
        );
END;
$function$;

-- Privileges espejo del estado endurecido (paso A de Fase 3 en main; en newa
-- el mismo estado). Solo service_role ejecuta la legacy.
REVOKE EXECUTE ON FUNCTION public.crear_tpv_completo(bigint, bigint, character varying, jsonb, jsonb[], jsonb[], uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.crear_tpv_completo(bigint, bigint, character varying, jsonb, jsonb[], jsonb[], uuid) TO service_role;

-- Verificacion: el cuerpo ya no debe referenciar la columna configuracion
-- en el INSERT a app_dat_tpv.
SELECT p.proname,
       p.prosecdef AS definer,
       has_function_privilege('service_role', p.oid, 'EXECUTE') AS svc_exec,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_exec
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.proname = 'crear_tpv_completo';

COMMIT;
