-- ============================================================================
--  Plan de prueba a costo 0 + licencia activa para la TIENDA 65 ("test")
--
--  QUÉ HACE
--    1. Crea (idempotente) un plan `WAPI Prueba 0` con precio 0.
--    2. Deja a la tienda 65 una licencia ACTIVA (estado = 2) apuntando a ese
--       plan, con un mes de vigencia.
--
--  POR QUÉ ASÍ
--    · `WapiLicenciaPlan.precioVigente` = `precio_promocional ?? precio_mensual`,
--      y `esPruebaGratis` es `precioVigente == 0`. Con `precio_mensual = 0` y
--      `precio_promocional = NULL` el plan queda marcado como prueba por el
--      propio modelo, sin columnas nuevas.
--    · `WapiLicencia.isActive` exige `estado = 2` (activa) y `fecha_fin` futuro.
--      Por eso se pone estado 2 y se garantiza al menos un mes.
--    · Existe el índice único parcial `uq_wapi_licencia_tienda_viva` sobre
--      `(id_tienda) WHERE estado IN (1,2)`: una tienda no puede tener dos
--      licencias vivas. El script ACTUALIZA la viva si ya existe en vez de
--      insertar otra, así que se puede correr dos veces.
--
--  OJO CON EL PLAN "VIGENTE"
--    `WapiLicenciaService.getPlanVigente()` devuelve el plan activo con **id más
--    bajo** (ORDER BY id ASC LIMIT 1). El plan 1 (`WAPI Mensual`, $15) seguirá
--    siendo el que se muestra en la pantalla de compra. Eso es lo correcto para
--    los clientes reales y no afecta a esta tienda (con licencia activa no ve la
--    oferta). Si quieres probar además el FLUJO de compra con el plan de $0,
--    usa el bloque opcional del final.
--
--  DOS COSAS QUE PUEDEN HACER QUE "NO SE VEA" Y NO SON DEL PLAN
--    1) La tienda 65 NO tiene fila en `app_dat_dueno` (solo un gerente). Con la
--       policy de licencia endurecida (`fn_user_can_access_tienda`, que incluye
--       gerente/supervisor/auditor) entrará el gerente, pero si el que prueba
--       entra como DUEÑO por su correo no tendrá acceso a la tienda y verá la
--       pantalla de compra. Comprobación de solo lectura:
--         SELECT t.id, t.denominacion,
--                (SELECT count(*) FROM app_dat_dueno   d WHERE d.id_tienda=t.id) AS duenos,
--                (SELECT count(*) FROM app_dat_gerente g WHERE g.id_tienda=t.id) AS gerentes
--           FROM app_dat_tienda t WHERE t.id = 65;
--    2) La tienda 65 no tiene suscripción en `app_suscripciones`. Este módulo NO
--       depende de ella (en el drawer es visible para todos y el único candado
--       es la licencia WAPI), así que no hace falta tocarla.

--
--  ROLLBACK
--    DELETE FROM public.app_wapi_licencia
--     WHERE id_tienda = 65 AND notas = 'Licencia de prueba a 0 (entorno de pruebas)';
--    DELETE FROM public.app_wapi_licencia_plan
--     WHERE denominacion = 'WAPI Prueba 0'
--       AND NOT EXISTS (SELECT 1 FROM public.app_wapi_licencia l
--                        WHERE l.id_plan = app_wapi_licencia_plan.id);
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_id_tienda     bigint := 65;
  v_tienda        text;
  v_id_plan       bigint;
  v_id_lic        bigint;
  v_fecha_fin     timestamptz;
  v_nota          text := 'Licencia de prueba a 0 (entorno de pruebas)';
BEGIN
  SELECT denominacion INTO v_tienda
    FROM public.app_dat_tienda WHERE id = v_id_tienda;

  IF v_tienda IS NULL THEN
    RAISE EXCEPTION
      'No existe la tienda %. Revisa el id antes de volver a ejecutar.',
      v_id_tienda;
  END IF;

  -- ── 1. Plan de prueba a 0 ────────────────────────────────────────────────
  SELECT id INTO v_id_plan
    FROM public.app_wapi_licencia_plan
   WHERE denominacion = 'WAPI Prueba 0'
   ORDER BY id
   LIMIT 1;

  IF v_id_plan IS NULL THEN
    INSERT INTO public.app_wapi_licencia_plan
      (denominacion, descripcion, precio_mensual, precio_promocional,
       duracion_meses_default, es_activo)
    VALUES
      ('WAPI Prueba 0',
       'Plan interno sin costo, para pruebas del módulo Notificación a '
       'Clientes. No debe asignarse a clientes reales.',
       0, NULL, 1, true)
    RETURNING id INTO v_id_plan;
  ELSE
    -- Idempotente: si ya existía y alguien le puso precio, se vuelve a 0.
    UPDATE public.app_wapi_licencia_plan
       SET precio_mensual    = 0,
           precio_promocional = NULL,
           es_activo          = true,
           updated_at         = now()
     WHERE id = v_id_plan;
  END IF;

  -- ── 2. Licencia viva de la tienda ────────────────────────────────────────
  SELECT id INTO v_id_lic
    FROM public.app_wapi_licencia
   WHERE id_tienda = v_id_tienda
     AND estado IN (1, 2)          -- en verificación o activa
   ORDER BY id DESC
   LIMIT 1;

  IF v_id_lic IS NULL THEN
    INSERT INTO public.app_wapi_licencia
      (id_tienda, id_plan, estado, fecha_inicio, fecha_fin, duracion_meses,
       monto_pagado, notas, solicitado_por, verificado_por, verificado_at)
    VALUES
      (v_id_tienda, v_id_plan, 2, now(), now() + interval '1 month', 1,
       0, v_nota, 'script:plan-prueba-0', 'script:plan-prueba-0', now())
    RETURNING id INTO v_id_lic;
  ELSE
    -- Ya había una licencia viva: se reapunta al plan 0 y se activa. Se amplía
    -- la vigencia a un mes desde hoy en vez de acortarla.
    UPDATE public.app_wapi_licencia
       SET id_plan        = v_id_plan,
           estado         = 2,
           fecha_inicio   = COALESCE(fecha_inicio, now()),
           fecha_fin      = GREATEST(COALESCE(fecha_fin, now()),
                                     now() + interval '1 month'),
           duracion_meses = GREATEST(duracion_meses, 1),
           monto_pagado   = 0,
           notas          = v_nota,
           verificado_por = 'script:plan-prueba-0',
           verificado_at  = now(),
           updated_at     = now()
     WHERE id = v_id_lic;
  END IF;

  SELECT fecha_fin INTO v_fecha_fin
    FROM public.app_wapi_licencia WHERE id = v_id_lic;

  RAISE NOTICE
    'Tienda % («%») → plan % (WAPI Prueba 0, precio 0) · licencia % activa hasta %',
    v_id_tienda, v_tienda, v_id_plan, v_id_lic, v_fecha_fin;
END
$$;

COMMIT;

-- ============================================================================
--  VERIFICACIÓN (debe devolver `activa = true` y `precio = 0`)
-- ============================================================================
-- SELECT l.id            AS licencia,
--        l.id_tienda,
--        t.denominacion  AS tienda,
--        p.denominacion  AS plan,
--        p.precio_mensual,
--        COALESCE(p.precio_promocional, p.precio_mensual) AS precio_vigente,
--        l.estado,
--        l.fecha_inicio,
--        l.fecha_fin,
--        (l.estado = 2 AND (l.fecha_fin IS NULL OR l.fecha_fin > now())) AS activa
--   FROM public.app_wapi_licencia l
--   JOIN public.app_dat_tienda t        ON t.id = l.id_tienda
--   JOIN public.app_wapi_licencia_plan p ON p.id = l.id_plan
--  WHERE l.id_tienda = 65;

-- ============================================================================
--  OPCIONAL · probar el FLUJO de compra con el plan de $0
--
--  Sólo si quieres que la pantalla de oferta muestre el plan de prueba en vez
--  del de $15. Afecta a TODAS las tiendas sin licencia mientras esté así, así
--  que déjalo apagado fuera de la ventana de prueba.
--
--    UPDATE public.app_wapi_licencia_plan SET es_activo = false WHERE id = 1;
--    -- ... probar ...
--    UPDATE public.app_wapi_licencia_plan SET es_activo = true  WHERE id = 1;
-- ============================================================================
