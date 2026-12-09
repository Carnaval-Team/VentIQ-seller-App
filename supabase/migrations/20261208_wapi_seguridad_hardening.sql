-- ============================================================================
--  Notificación a Clientes (WAPI) — endurecimiento de seguridad
--  Fecha: 2026-12-08
--  Idempotente: se puede ejecutar dos veces sin efecto colateral.
--
--  QUÉ ARREGLA (ver docs/planes/notificacion-clientes/PLAN.md, S1-S9 / R1-R7)
--    S2  anon tenía ALL sobre las 12 tablas app_wapi_*.
--    S1  app_wapi_sesion tenía policy blanket USING true / WITH CHECK true.
--    S4  app_wapi_licencia tenía SELECT USING true.
--    S3  fn_wapi_inspect_vault_token devolvía la service_role key a anon.
--    S7  anon podía forzar difusiones ajenas.
--    R1  sin UNIQUE por tienda en app_wapi_programacion.
--    R2  faltaban índices de app_wapi_envio_log (mensaje_id, id_programacion).
--    R3  fn_wapi_force_dispatch podía solaparse con el cron.
--    R6  fn_wapi_get_dashboard sin SET search_path.
--    R7  app_wapi_licencia/_plan sin trigger de updated_at.
--
--  QUÉ **NO** HACE
--    No toca Edge Functions. Los agujeros S5 (wapi-send-products con
--    verify_jwt=false + JWT sin firma) y S6 (wapi-send-text) se cierran
--    desplegando el código de _shared/auth.ts, no con SQL.
--    No crea el UNIQUE de app_wapi_envio_log: con 1660 filas históricas hay que
--    deduplicar antes. Script aparte: sql_updates/wapi_envio_log_dedupe.sql
--
--  ROLLBACK
--    No hay DROP de datos. Para revertir la policy:
--      DROP POLICY wapi_sesion_access ON public.app_wapi_sesion;
--      CREATE POLICY wapi_sesion_access ON public.app_wapi_sesion
--        FOR ALL TO public USING (true) WITH CHECK (true);
--    Para devolver los grants: GRANT ALL ON <tabla> TO anon; (no recomendado).
-- ============================================================================

BEGIN;

-- ────────────────────────────────────────────────────────────────────────────
-- S2 · anon no tiene nada que hacer aquí.
--      El módulo se usa siempre con sesión autenticada; la app móvil/web manda
--      el JWT del usuario. Si en el futuro algo necesita anon, se concede
--      tabla por tabla y con una policy que lo justifique.
-- ────────────────────────────────────────────────────────────────────────────
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT c.relname
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relkind = 'r'
       AND c.relname LIKE 'app\_wapi\_%'
  LOOP
    EXECUTE format(
      'REVOKE ALL ON TABLE public.%I FROM anon', r.relname);
    EXECUTE format(
      'REVOKE ALL ON TABLE public.%I FROM PUBLIC', r.relname);
    EXECUTE format(
      'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.%I TO authenticated',
      r.relname);
    EXECUTE format(
      'GRANT ALL ON TABLE public.%I TO service_role', r.relname);
  END LOOP;
END
$$;

-- ────────────────────────────────────────────────────────────────────────────
-- S1 · app_wapi_sesion: la policy permitía leer/escribir sesiones de CUALQUIER
--      tienda. Se ancla al mismo helper que usan las demás tablas del módulo.
-- ────────────────────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS wapi_sesion_access ON public.app_wapi_sesion;
CREATE POLICY wapi_sesion_access
  ON public.app_wapi_sesion
  FOR ALL
  TO authenticated
  USING (public.fn_user_can_access_tienda(id_tienda))
  WITH CHECK (public.fn_user_can_access_tienda(id_tienda));

-- ────────────────────────────────────────────────────────────────────────────
-- S4 · app_wapi_licencia: el SELECT USING true dejaba listar las licencias de
--      todas las tiendas. Se limita a las tiendas del usuario.
-- ────────────────────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS wapi_lic_select_propia ON public.app_wapi_licencia;
CREATE POLICY wapi_lic_select_propia
  ON public.app_wapi_licencia
  FOR SELECT
  TO authenticated
  USING (public.fn_user_can_access_tienda(id_tienda));

-- ────────────────────────────────────────────────────────────────────────────
-- S3 · fn_wapi_inspect_vault_token: herramienta de operador. Devuelve prefijo,
--      sufijo y payload de la service_role key. Fuera del alcance de cualquier
--      usuario de app (y de anon, que la tenía).
-- ────────────────────────────────────────────────────────────────────────────
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = 'fn_wapi_inspect_vault_token'
  ) THEN
    REVOKE ALL ON FUNCTION public.fn_wapi_inspect_vault_token()
      FROM PUBLIC, anon, authenticated;
    GRANT EXECUTE ON FUNCTION public.fn_wapi_inspect_vault_token()
      TO service_role;
  END IF;
END
$$;

-- ────────────────────────────────────────────────────────────────────────────
-- S7 / ruido · RPC de operador: fuera anon y PUBLIC. `authenticated` se queda
--      porque la propia función valida fn_user_can_access_tienda.
-- ────────────────────────────────────────────────────────────────────────────
DO $$
DECLARE
  f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'fn_wapi_dispatch_diario()',
    'fn_wapi_session_watchdog()',
    'fn_wapi_agotado_check()',
    'fn_wapi_recalc_next_run()',
    'fn_wapi_set_updated_at()'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION public.%s FROM PUBLIC, anon, authenticated', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION public.%s TO service_role', f);
  END LOOP;

  FOREACH f IN ARRAY ARRAY[
    'fn_wapi_force_dispatch(bigint)',
    'fn_wapi_dispatch_debug(bigint)',
    'fn_wapi_get_dashboard(bigint)',
    'fn_wapi_session_recovery_report(bigint)',
    'fn_wapi_agotado_stock_total(bigint,bigint)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION public.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION public.%s TO authenticated, service_role', f);
  END LOOP;
END
$$;

-- ────────────────────────────────────────────────────────────────────────────
-- R6 · search_path fijo en la RPC que no lo tenía (SECURITY DEFINER sin
--      search_path es escalada de privilegios por shadowing de funciones).
-- ────────────────────────────────────────────────────────────────────────────
ALTER FUNCTION public.fn_wapi_get_dashboard(bigint)
  SET search_path = public, pg_temp;

-- ────────────────────────────────────────────────────────────────────────────
-- R3 · fn_wapi_force_dispatch: no se puede disparar dos veces lo mismo.
--      - toma un advisory lock por programación (se libera al terminar la tx);
--      - si la programación está apagada, no dispara;
--      - si ya está vencida (next_run_at <= now), el cron la está despachando:
--        forzarla duplicaría la difusión.
--      Mantiene la firma, las claves de respuesta y el contrato que lee la app
--      (`request_id`), y añade `omitido`/`motivo` para que la UI pueda explicar.
-- ────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.fn_wapi_force_dispatch(p_id_programacion bigint)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'vault', 'net'
AS $fn$
DECLARE
  v_url        text;
  v_token      text;
  v_id_tienda  bigint;
  v_activa     boolean;
  v_next_run   timestamptz;
  v_request_id bigint;
BEGIN
  -- Lock por programación: si otra llamada ya está despachando esta misma,
  -- esta se rinde en vez de encolar un segundo envío.
  IF NOT pg_try_advisory_xact_lock(hashtext('wapi_force:' || p_id_programacion)) THEN
    RETURN jsonb_build_object(
      'success', false,
      'omitido', true,
      'motivo',  'ya_en_curso',
      'id_programacion', p_id_programacion,
      'message', 'Ya hay un envío de esta programación en curso. Espera a que termine.'
    );
  END IF;

  SELECT id_tienda, activa, next_run_at
    INTO v_id_tienda, v_activa, v_next_run
    FROM public.app_wapi_programacion
   WHERE id = p_id_programacion;

  IF v_id_tienda IS NULL THEN
    RAISE EXCEPTION 'Programación % no existe', p_id_programacion;
  END IF;

  IF NOT public.fn_user_can_access_tienda(v_id_tienda) THEN
    RAISE EXCEPTION 'No autorizado';
  END IF;

  IF COALESCE(v_activa, false) IS FALSE THEN
    RETURN jsonb_build_object(
      'success', false,
      'omitido', true,
      'motivo',  'programacion_inactiva',
      'id_programacion', p_id_programacion,
      'message', 'La programación está desactivada. Actívala antes de probarla.'
    );
  END IF;

  -- Vencida = el job del cron ya la tomó (o la va a tomar en el próximo tick,
  -- que corre cada minuto). Forzar aquí es exactamente el doble envío.
  IF v_next_run IS NOT NULL AND v_next_run <= now() THEN
    RETURN jsonb_build_object(
      'success', false,
      'omitido', true,
      'motivo',  'cron_pendiente',
      'id_programacion', p_id_programacion,
      'next_run_at', v_next_run,
      'message', 'El envío automático ya está pendiente para ahora mismo; se dispara solo.'
    );
  END IF;

  SELECT decrypted_secret INTO v_url
    FROM vault.decrypted_secrets WHERE name = 'wapi_supabase_url';

  SELECT decrypted_secret INTO v_token
    FROM vault.decrypted_secrets WHERE name = 'wapi_service_role_key';

  IF v_url IS NULL OR v_token IS NULL THEN
    RAISE EXCEPTION 'Faltan secretos en Vault';
  END IF;

  v_url := rtrim(v_url, '/') || '/functions/v1/wapi-cron-dispatch';

  SELECT net.http_post(
    url     := v_url,
    headers := jsonb_build_object(
                 'Authorization', 'Bearer ' || v_token,
                 'apikey',        v_token,
                 'Content-Type',  'application/json'
               ),
    body    := jsonb_build_object('id_programacion', p_id_programacion)
  ) INTO v_request_id;

  RETURN jsonb_build_object(
    'success',         true,
    'omitido',         false,
    'request_id',      v_request_id,
    'url',             v_url,
    'id_programacion', p_id_programacion,
    'note',            'Llamada disparada con apikey. Revisa fn_wapi_dispatch_debug.'
  );
END
$fn$;

REVOKE ALL ON FUNCTION public.fn_wapi_force_dispatch(bigint)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_wapi_force_dispatch(bigint)
  TO authenticated, service_role;

-- ────────────────────────────────────────────────────────────────────────────
-- R1 · una sola programación por tienda. Se crea sólo si no hay duplicados
--      hoy; si los hubiera, se avisa y no se rompe la migración.
--      (Hoy producción tiene 0 filas: es el momento de poner la restricción.)
-- ────────────────────────────────────────────────────────────────────────────
DO $$
DECLARE
  v_dupes bigint;
BEGIN
  SELECT count(*) INTO v_dupes
    FROM (
      SELECT id_tienda
        FROM public.app_wapi_programacion
       GROUP BY id_tienda
      HAVING count(*) > 1
    ) d;

  IF v_dupes > 0 THEN
    RAISE WARNING
      'app_wapi_programacion: % tienda(s) con más de una programación. '
      'NO se creó uq_wapi_programacion_tienda; revisa y deduplica primero.',
      v_dupes;
  ELSE
    CREATE UNIQUE INDEX IF NOT EXISTS uq_wapi_programacion_tienda
      ON public.app_wapi_programacion (id_tienda);
  END IF;
END
$$;

-- ────────────────────────────────────────────────────────────────────────────
-- R2 · índices que faltaban. No son cosméticos: el webhook hace
--      UPDATE ... WHERE mensaje_id = ? en cada ack y hoy recorre la tabla.
-- ────────────────────────────────────────────────────────────────────────────
CREATE INDEX IF NOT EXISTS idx_wapi_log_mensaje
  ON public.app_wapi_envio_log (mensaje_id);

CREATE INDEX IF NOT EXISTS idx_wapi_log_programacion
  ON public.app_wapi_envio_log (id_programacion);

CREATE INDEX IF NOT EXISTS idx_wapi_log_pendientes
  ON public.app_wapi_envio_log (id_tienda, estado)
  WHERE estado <> 'enviado';

CREATE INDEX IF NOT EXISTS idx_wapi_prog_dest_destinatario
  ON public.app_wapi_programacion_destinatario (id_destinatario);

CREATE INDEX IF NOT EXISTS idx_wapi_prog_prod_producto
  ON public.app_wapi_programacion_producto (id_producto);

CREATE INDEX IF NOT EXISTS idx_wapi_destinatario_sesion
  ON public.app_wapi_destinatario (id_sesion);

-- ────────────────────────────────────────────────────────────────────────────
-- R7 · updated_at que miente. El trigger ya existe y se usa en sesion y
--      agotado_config; faltaba en las dos tablas de licencia.
-- ────────────────────────────────────────────────────────────────────────────
DO $$
DECLARE
  t text;
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = 'fn_wapi_set_updated_at'
  ) THEN
    FOREACH t IN ARRAY ARRAY['app_wapi_licencia', 'app_wapi_licencia_plan'] LOOP
      IF EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public' AND table_name = t
           AND column_name = 'updated_at'
      ) AND NOT EXISTS (
        SELECT 1 FROM pg_trigger tg
          JOIN pg_class c ON c.oid = tg.tgrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public' AND c.relname = t
           AND tg.tgname = 'trg_' || t || '_updated_at'
      ) THEN
        EXECUTE format(
          'CREATE TRIGGER %I BEFORE UPDATE ON public.%I '
          'FOR EACH ROW EXECUTE FUNCTION public.fn_wapi_set_updated_at()',
          'trg_' || t || '_updated_at', t);
      END IF;
    END LOOP;
  END IF;
END
$$;

COMMIT;

-- ============================================================================
--  VERIFICACIÓN (ejecutar a mano después de aplicar; todo debe dar el valor
--  esperado que se indica en cada comentario)
-- ============================================================================
-- 1) anon sin privilegios en ninguna tabla del módulo → 0 filas
--    SELECT table_name, privilege_type
--      FROM information_schema.role_table_grants
--     WHERE grantee = 'anon' AND table_name LIKE 'app\_wapi\_%';
--
-- 2) policy de sesiones anclada a la tienda → 1 fila con fn_user_can_access_tienda
--    SELECT polname, pg_get_expr(polqual, polrelid)
--      FROM pg_policy WHERE polrelid = 'public.app_wapi_sesion'::regclass;
--
-- 3) nadie salvo service_role ejecuta la inspectora de Vault → solo service_role
--    SELECT r.rolname, has_function_privilege(r.oid,
--             'public.fn_wapi_inspect_vault_token()', 'EXECUTE') AS puede
--      FROM pg_roles r
--     WHERE r.rolname IN ('anon','authenticated','service_role');
--
-- 4) índices nuevos presentes → 7 filas
--    SELECT indexname FROM pg_indexes
--     WHERE schemaname = 'public' AND tablename LIKE 'app\_wapi\_%'
--       AND indexname IN ('idx_wapi_log_mensaje','idx_wapi_log_programacion',
--                         'idx_wapi_log_pendientes','idx_wapi_prog_dest_destinatario',
--                         'idx_wapi_prog_prod_producto','idx_wapi_destinatario_sesion',
--                         'uq_wapi_programacion_tienda');
-- ============================================================================
