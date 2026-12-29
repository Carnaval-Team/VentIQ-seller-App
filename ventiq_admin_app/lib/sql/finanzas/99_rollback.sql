-- Finanzas · Gastos: reversión de 01_gastos_estructura.sql, 02_gastos_funciones.sql
-- y 03_gastos_en_reportes.sql.
--
-- Deja la base como estaba antes del paquete:
--   * restaura los cuerpos originales de fn_registrar_asignaciones_gasto,
--     fn_count_pending_operations_optimized y de las 5 funciones de reportes;
--   * recrea el trigger trg_registrar_gasto_post_recepcion;
--   * elimina las funciones nuevas, la vista y los permisos/RLS nuevos;
--   * devuelve RLS y GRANT a la línea base de main o de newa.
--
-- Lo aditivo que no rompe al cliente antiguo (columnas de catálogo, de
-- historial/egresos procesados, el detalle de historial y las filas sembradas
-- de catálogo/estados de depósito) se conserva: no hay pérdida de datos.
-- Las columnas nuevas de app_cont_gastos sí se eliminan porque son NOT NULL y
-- el cliente antiguo no las envía; por eso, si ya hay gastos registrados, el
-- script se detiene y pide exportar/decidir antes de continuar.
--
-- Detección de entorno: main tiene ~155 tiendas y newa ~14 (mismo criterio que
-- AGENTS.md). Si el número de tiendas no encaja con el entorno esperado, NO
-- ejecutar: revisar primero.

BEGIN;

CREATE TEMP TABLE _rollback_entorno ON COMMIT DROP AS
SELECT (SELECT count(*) FROM public.app_dat_tienda) > 80 AS es_main;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.app_cont_gastos) THEN
    RAISE EXCEPTION 'Hay % gastos registrados: la reversión eliminaría columnas con datos. Exporte y decida antes de revertir',
      (SELECT count(*) FROM public.app_cont_gastos);
  END IF;
END $$;

-- 1. Funciones de reportes: deshace el reemplazo de 03 (vuelve a app_cont_gastos).
DO $$
DECLARE r record; v_parcheadas integer := 0;
BEGIN
  FOR r IN SELECT oid, proname, prosrc FROM pg_proc
           WHERE pronamespace = 'public'::regnamespace
             AND proname IN ('fn_fin_resumen', 'fn_fin_tendencias', 'fn_fin_presupuesto_vs_real',
                             'fn_fin_flujo_caja', 'obtener_analisis_tienda')
  LOOP
    IF r.prosrc ~ '\mapp_v_gasto_confirmado\M' THEN
      EXECUTE regexp_replace(pg_get_functiondef(r.oid), '\mapp_v_gasto_confirmado\M', 'app_cont_gastos', 'g');
    ELSIF r.prosrc !~ '\mapp_cont_gastos\M' THEN
      RAISE EXCEPTION '% ya no lee gastos: revisar antes de revertir', r.proname;
    END IF;
    v_parcheadas := v_parcheadas + 1;
  END LOOP;
  IF v_parcheadas <> 5 THEN
    RAISE EXCEPTION 'Se esperaban 5 funciones de reportes y hay %', v_parcheadas;
  END IF;
END $$;

-- 2. Políticas nuevas y funciones nuevas ---------------------------------------
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT tablename, policyname FROM pg_policies
           WHERE schemaname = 'public' AND tablename IN (
             'app_cont_gastos', 'app_cont_gasto_asignacion', 'app_cont_historial_gastos',
             'app_cont_egresos_procesados', 'app_cont_historial_actividades',
             'app_cont_centro_costo', 'app_nom_categoria_gasto', 'app_nom_subcategoria_gasto',
             'app_cont_aprobacion_gastos')
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', r.policyname, r.tablename);
  END LOOP;

  IF to_regclass('public.app_cont_config_financiera') IS NOT NULL THEN
    EXECUTE 'DROP POLICY IF EXISTS config_financiera_select ON public.app_cont_config_financiera';
  END IF;

  FOR r IN SELECT oid::regprocedure AS fn FROM pg_proc
           WHERE pronamespace = 'public'::regnamespace
             AND (proname LIKE 'fn\_gasto\_%' OR proname LIKE '\_gasto\_%')
  LOOP
    EXECUTE format('DROP FUNCTION %s', r.fn);
  END LOOP;

  -- Tabla nueva de límite financiero (fase 4). Las aprobaciones y sus gastos
  -- se conservan como datos; solo se revierte la estructura nueva.
  DROP TABLE IF EXISTS public.app_cont_config_financiera;
  DROP INDEX IF EXISTS public.uq_aprobacion_gasto_pendiente;
  DROP INDEX IF EXISTS public.idx_aprobacion_gastos_tienda_estado;
  ALTER TABLE public.app_cont_aprobacion_gastos
    DROP CONSTRAINT IF EXISTS app_cont_aprobacion_gastos_id_gasto_fkey;
END $$;

DROP VIEW IF EXISTS public.app_v_gasto_confirmado;

-- 3. Cuerpos originales --------------------------------------------------------
-- Copiado de main antes de aplicar el paquete (G1: insertaba id_asignacion NULL
-- en app_cont_log_costos cuando no había reglas).
CREATE OR REPLACE FUNCTION public.fn_registrar_asignaciones_gasto()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog', 'public' AS $function$
DECLARE
    v_asignacion RECORD;
    v_total_asignado NUMERIC := 0;
BEGIN
    -- Buscar todas las asignaciones de costo que coincidan con:
    -- - Mismo tipo de costo
    -- - Misma tienda O mismo centro de costo
    FOR v_asignacion IN
        SELECT
            ac.id,
            ac.porcentaje_asignacion,
            ac.id_producto,
            ac.id_tienda,
            ac.id_centro_costo
        FROM public.app_cont_asignacion_costos ac
        WHERE ac.id_tipo_costo = NEW.id_tipo_costo
          AND (
            (ac.id_tienda IS NOT NULL AND ac.id_tienda = NEW.id_tienda)
            OR
            (ac.id_centro_costo IS NOT NULL AND ac.id_centro_costo = NEW.id_centro_costo)
          )
    LOOP
        -- Calcular monto asignado
        INSERT INTO public.app_cont_gasto_asignacion (
            id_gasto,
            id_asignacion,
            monto_asignado,
            created_at
        )
        VALUES (
            NEW.id,
            v_asignacion.id,
            NEW.monto * (v_asignacion.porcentaje_asignacion / 100.0),
            NOW()
        );

        v_total_asignado := v_total_asignado + (NEW.monto * (v_asignacion.porcentaje_asignacion / 100.0));
    END LOOP;

    -- Si no se encontró ninguna asignación, registrar advertencia
    IF v_total_asignado = 0 THEN
        INSERT INTO public.app_cont_historial_gastos (
            id_gasto_original,
            id_subcategoria_gasto,
            monto,
            fecha,
            id_centro_costo,
            id_tienda,
            id_tipo_costo,
            accion,
            realizado_por,
            fecha_modificacion,
            descripcion_cambio
        )
        VALUES (
            NEW.id,
            NEW.id_subcategoria_gasto,
            NEW.monto,
            NEW.fecha,
            NEW.id_centro_costo,
            NEW.id_tienda,
            NEW.id_tipo_costo,
            'ADVERTENCIA_SIN_ASIGNACION',
            NEW.uuid,
            NOW(),
            'Gasto registrado pero no se encontró ninguna regla de asignación de costo aplicable'
        );
    END IF;

    -- Registrar en log de costos
    INSERT INTO public.app_cont_log_costos (
        id_asignacion,
        id_historico,
        accion,
        cambios,
        realizado_por,
        fecha_operacion
    )
    VALUES (
        v_asignacion.id,
        NULL,
        'ASIGNACION_AUTOMATICA',
        FORMAT('Gasto ID %s: Se asignaron %s CUP distribuidos según reglas de costo.', NEW.id, v_total_asignado::TEXT),
        NEW.uuid,
        NOW()
    );

    RETURN NEW;
END;$function$;

-- Copiado de main antes de aplicar el paquete (G7: contador viejo).
CREATE OR REPLACE FUNCTION public.fn_count_pending_operations_optimized(
  p_id_tienda bigint, p_fecha_inicio date DEFAULT NULL::date,
  p_fecha_fin date DEFAULT NULL::date, p_user_uuid uuid DEFAULT NULL::uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
    v_recepciones_count INTEGER := 0;
    v_entregas_count INTEGER := 0;
    v_total_count INTEGER := 0;
    v_user_tienda_id BIGINT;
    v_resultado JSON;
    v_debug_info TEXT := '';
BEGIN
    -- LOG: Inicio de función
    v_debug_info := format('INICIO - Tienda: %s, Usuario: %s, Fechas: %s a %s',
        p_id_tienda, p_user_uuid, p_fecha_inicio, p_fecha_fin);
    RAISE NOTICE 'fn_count_pending_operations_optimized: %', v_debug_info;

    -- VALIDACIÓN DE SEGURIDAD: Verificar que el usuario tiene acceso a la tienda
    IF p_user_uuid IS NOT NULL THEN
        BEGIN
            SELECT t.id INTO v_user_tienda_id
            FROM app_dat_tienda t
            INNER JOIN app_dat_tpv tpv ON tpv.id_tienda = t.id
            INNER JOIN app_dat_vendedor v ON v.id_tpv = tpv.id
            WHERE v.uuid = p_user_uuid
            AND t.id = p_id_tienda
            LIMIT 1;

            RAISE NOTICE 'Validación usuario - Tienda encontrada: %', v_user_tienda_id;
            IF v_user_tienda_id IS NULL THEN
            SELECT aud.id INTO v_user_tienda_id from auditor as aud
            WHERE aud.uuid = p_user_uuid
            AND aud.id_tienda = p_id_tienda
            LIMIT 1;
            END IF;

            IF v_user_tienda_id IS NULL THEN
                RAISE NOTICE 'ERROR: Usuario no autorizado para tienda %', p_id_tienda;
                RETURN json_build_object(
                    'success', false,
                    'error', 'Usuario no autorizado para esta tienda',
                    'debug_info', v_debug_info,
                    'total_count', 0,
                    'recepciones_count', 0,
                    'entregas_count', 0
                );
            END IF;
        EXCEPTION
            WHEN OTHERS THEN
                RAISE NOTICE 'ERROR en validación usuario: % %', SQLSTATE, SQLERRM;
                RETURN json_build_object(
                    'success', false,
                    'error', format('Error validación usuario: %s', SQLERRM),
                    'debug_info', v_debug_info,
                    'total_count', 0
                );
        END;
    END IF;

    -- VALIDAR PARÁMETROS DE ENTRADA
    IF p_id_tienda IS NULL OR p_id_tienda <= 0 THEN
        RAISE NOTICE 'ERROR: ID de tienda inválido: %', p_id_tienda;
        RETURN json_build_object(
            'success', false,
            'error', 'ID de tienda inválido',
            'debug_info', v_debug_info,
            'total_count', 0
        );
    END IF;

    -- CONTAR RECEPCIONES PENDIENTES (CON LOGGING)
    BEGIN
        RAISE NOTICE 'Iniciando conteo de recepciones...';

        SELECT COUNT(*)
        INTO v_recepciones_count
        FROM app_dat_operacion_recepcion r
        INNER JOIN app_dat_operaciones o ON o.id = r.id_operacion
        WHERE o.id_tienda = p_id_tienda
        AND o.id_tipo_operacion = 1 -- Solo recepciones por compra
        AND (p_fecha_inicio IS NULL OR r.created_at::DATE >= p_fecha_inicio)
        AND (p_fecha_fin IS NULL OR r.created_at::DATE <= p_fecha_fin)
        AND NOT EXISTS (
            SELECT 1
            FROM app_cont_gastos g
            WHERE g.tipo_origen IN ('recepcion', 'operacion_recepcion')
            AND g.id_referencia_origen = r.id_operacion
        );

        RAISE NOTICE 'Recepciones pendientes encontradas: %', v_recepciones_count;

    EXCEPTION
        WHEN OTHERS THEN
            RAISE NOTICE 'ERROR contando recepciones: % %', SQLSTATE, SQLERRM;
            RETURN json_build_object(
                'success', false,
                'error', format('Error contando recepciones: %s', SQLERRM),
                'debug_info', v_debug_info,
                'sqlstate', SQLSTATE,
                'total_count', 0
            );
    END;

    -- CONTAR ENTREGAS DE EFECTIVO PENDIENTES (CON LOGGING)
    BEGIN
        RAISE NOTICE 'Iniciando conteo de entregas de efectivo...';

        SELECT COUNT(*)
        INTO v_entregas_count
        FROM app_dat_entregas_parciales_caja e
        INNER JOIN app_dat_caja_turno ct ON ct.id = e.id_turno
        INNER JOIN app_dat_tpv tpv ON tpv.id = ct.id_tpv
        WHERE tpv.id_tienda = p_id_tienda
        AND (p_fecha_inicio IS NULL OR e.fecha_entrega >= p_fecha_inicio)
        AND (p_fecha_fin IS NULL OR e.fecha_entrega <= p_fecha_fin)
        AND NOT EXISTS (
            SELECT 1
            FROM app_cont_gastos g
            WHERE g.tipo_origen IN ('entrega_efectivo', 'egreso_efectivo')
            AND g.id_referencia_origen = e.id
        )
        AND NOT EXISTS (
            SELECT 1
            FROM app_cont_egresos_procesados ep
            WHERE ep.id_egreso = e.id
            AND ep.estado = 'rechazado'
        );

        RAISE NOTICE 'Entregas de efectivo pendientes encontradas: %', v_entregas_count;

    EXCEPTION
        WHEN OTHERS THEN
            RAISE NOTICE 'ERROR contando entregas (no crítico): % %', SQLSTATE, SQLERRM;
            -- No es crítico, continuar con v_entregas_count = 0
            v_entregas_count := 0;
    END;

    -- CALCULAR TOTAL
    v_total_count := v_recepciones_count + v_entregas_count;
    RAISE NOTICE 'Total calculado: % (Recepciones: % + Entregas: %)',
        v_total_count, v_recepciones_count, v_entregas_count;

    -- CONSTRUIR RESULTADO
    v_resultado := json_build_object(
        'success', true,
        'total_count', v_total_count,
        'recepciones_count', v_recepciones_count,
        'entregas_count', v_entregas_count,
        'fecha_calculo', NOW(),
        'tienda_id', p_id_tienda,
        'debug_info', v_debug_info,
        'periodo', CASE
            WHEN p_fecha_inicio IS NOT NULL AND p_fecha_fin IS NOT NULL THEN
                json_build_object(
                    'inicio', p_fecha_inicio,
                    'fin', p_fecha_fin
                )
            ELSE NULL
        END
    );

    RAISE NOTICE 'Función completada exitosamente: %', v_resultado;
    RETURN v_resultado;

EXCEPTION
    WHEN OTHERS THEN
        -- MANEJO SEGURO DE ERRORES CON LOGGING
        RAISE NOTICE 'ERROR GENERAL: % % - Debug: %', SQLSTATE, SQLERRM, v_debug_info;
        RETURN json_build_object(
            'success', false,
            'error', 'Error interno del servidor',
            'error_detail', SQLERRM,
            'error_code', SQLSTATE,
            'debug_info', v_debug_info,
            'total_count', 0,
            'recepciones_count', 0,
            'entregas_count', 0
        );
END;$function$;

-- 4. Trigger original ----------------------------------------------------------
DROP TRIGGER IF EXISTS trg_registrar_gasto_post_recepcion ON public.app_dat_estado_operacion;
CREATE TRIGGER trg_registrar_gasto_post_recepcion
  AFTER INSERT ON public.app_dat_estado_operacion
  FOR EACH ROW WHEN ((new.estado = 2))
  EXECUTE FUNCTION public.fn_registrar_gasto_por_recepcion();

-- 5. Permisos de funciones antiguas --------------------------------------------
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT oid::regprocedure AS fn FROM pg_proc
           WHERE pronamespace = 'public'::regnamespace
             AND proname IN ('fn_registrar_gasto', 'fn_modificar_gasto', 'fn_eliminar_gasto')
  LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO PUBLIC, anon, authenticated, service_role', r.fn);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.fn_count_pending_operations_optimized(bigint, date, date, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.fn_count_pending_operations_optimized(bigint, date, date, uuid)
  TO anon, authenticated, service_role;

-- Aprobaciones: cuerpos originales (R5 seguía sin crear/confirmar el gasto).
CREATE OR REPLACE FUNCTION public.fn_fin_listar_aprobaciones(
  p_id_tienda bigint, p_estado smallint DEFAULT NULL::smallint)
RETURNS jsonb LANGUAGE plpgsql AS $function$
begin
    perform fn_fin_guardia(p_id_tienda);
    return coalesce((
        select jsonb_agg(to_jsonb(a) order by a.created_at desc)
        from app_cont_aprobacion_gastos a
        where a.id_tienda = p_id_tienda
          and (p_estado is null or a.estado = p_estado)
    ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fn_fin_resolver_aprobacion(
  p_id_aprobacion bigint, p_estado smallint, p_motivo text DEFAULT NULL::text)
RETURNS boolean LANGUAGE plpgsql AS $function$
declare
    v_tienda bigint;
begin
    if p_estado not in (2, 3) then
        raise exception 'Estado inválido: %', p_estado;
    end if;

    select id_tienda into v_tienda
    from app_cont_aprobacion_gastos
    where id = p_id_aprobacion;

    if v_tienda is null then
        raise exception 'Aprobación no encontrada: %', p_id_aprobacion;
    end if;

    perform fn_fin_guardia(v_tienda);

    update app_cont_aprobacion_gastos
    set estado = p_estado,
        motivo = p_motivo,
        resuelto_por = auth.uid(),
        resuelto_at = now()
    where id = p_id_aprobacion;

    return true;
end;
$function$;
GRANT EXECUTE ON FUNCTION public.fn_fin_listar_aprobaciones(bigint, smallint),
  public.fn_fin_resolver_aprobacion(bigint, smallint, text)
  TO PUBLIC, anon, authenticated, service_role;

-- 6. Columnas nuevas de app_cont_gastos ----------------------------------------
-- Solo se llega aquí con la tabla vacía (comprobado al inicio).
ALTER TABLE public.app_cont_gastos
  DROP CONSTRAINT IF EXISTS app_cont_gastos_monto_positivo,
  DROP CONSTRAINT IF EXISTS app_cont_gastos_origen_coherente,
  DROP CONSTRAINT IF EXISTS app_cont_gastos_anulacion_coherente;
DROP INDEX IF EXISTS public.uq_gasto_egreso_activo;
DROP INDEX IF EXISTS public.uq_gasto_client_uuid;
DROP INDEX IF EXISTS public.uq_gasto_deposito;
DROP INDEX IF EXISTS public.uq_gasto_movimiento_fdi;
ALTER TABLE public.app_cont_gastos
  DROP COLUMN IF EXISTS descripcion,
  DROP COLUMN IF EXISTS moneda,
  DROP COLUMN IF EXISTS tasa_cup,
  DROP COLUMN IF EXISTS monto_cup,
  DROP COLUMN IF EXISTS id_medio_pago,
  DROP COLUMN IF EXISTS beneficiario,
  DROP COLUMN IF EXISTS comprobante,
  DROP COLUMN IF EXISTS naturaleza,
  DROP COLUMN IF EXISTS funcion,
  DROP COLUMN IF EXISTS relacion_operacion,
  DROP COLUMN IF EXISTS comportamiento,
  DROP COLUMN IF EXISTS estado,
  DROP COLUMN IF EXISTS origen_dinero,
  DROP COLUMN IF EXISTS id_egreso,
  DROP COLUMN IF EXISTS id_banco,
  DROP COLUMN IF EXISTS id_deposito,
  DROP COLUMN IF EXISTS id_cuenta_fdi,
  DROP COLUMN IF EXISTS id_movimiento_fdi,
  DROP COLUMN IF EXISTS id_movimiento_devolucion,
  DROP COLUMN IF EXISTS client_uuid,
  DROP COLUMN IF EXISTS anulado_por,
  DROP COLUMN IF EXISTS anulado_at,
  DROP COLUMN IF EXISTS motivo_anulacion,
  DROP COLUMN IF EXISTS updated_at;
DROP INDEX IF EXISTS public.idx_historial_gastos_original;

-- 7. RLS, políticas y GRANT de la línea base -----------------------------------
DO $$
DECLARE
  v_main boolean;
  t text;
  mesas constant text[] := ARRAY[
    'app_cont_gastos', 'app_cont_gasto_asignacion', 'app_cont_historial_gastos',
    'app_cont_egresos_procesados', 'app_cont_historial_actividades',
    'app_cont_centro_costo', 'app_nom_categoria_gasto', 'app_nom_subcategoria_gasto'];
  con_rls constant text[] := ARRAY[
    'app_cont_centro_costo', 'app_nom_categoria_gasto', 'app_nom_subcategoria_gasto'];
BEGIN
  SELECT es_main INTO v_main FROM _rollback_entorno;
  FOREACH t IN ARRAY mesas LOOP
    IF v_main THEN
      -- main: gastos sin RLS; catálogo y centros con RLS y política abierta a authenticated.
      IF t = ANY (con_rls) THEN
        EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
        EXECUTE format('CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (true) WITH CHECK (true)',
          t || '_authenticated_all', t);
      ELSE
        EXECUTE format('ALTER TABLE public.%I DISABLE ROW LEVEL SECURITY', t);
      END IF;
      EXECUTE format('GRANT ALL ON public.%I TO anon, authenticated, service_role', t);
    ELSE
      -- newa: RLS en todas y política authenticated_all.
      EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
      EXECUTE format('CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (true) WITH CHECK (true)',
        t || '_authenticated_all', t);
      EXECUTE format('REVOKE ALL ON public.%I FROM anon', t);
      EXECUTE format('GRANT ALL ON public.%I TO authenticated, service_role', t);
    END IF;
  END LOOP;

  -- La tabla de aprobaciones y su política abierta ya existían en main y newa.
  EXECUTE 'DROP POLICY IF EXISTS aprobaciones_gasto_select ON public.app_cont_aprobacion_gastos';
  EXECUTE 'CREATE POLICY app_cont_aprobacion_gastos_all ON public.app_cont_aprobacion_gastos '
    'FOR ALL TO authenticated '
    'USING (public.fn_user_can_access_tienda(id_tienda)) '
    'WITH CHECK (public.fn_user_can_access_tienda(id_tienda))';
  EXECUTE 'GRANT SELECT, INSERT, UPDATE, DELETE ON public.app_cont_aprobacion_gastos TO authenticated';
END $$;

COMMIT;
