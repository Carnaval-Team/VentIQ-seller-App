-- ============================================================================
-- 04_acciones.sql — Combustibles (fase 6): acciones del isotanque
--
-- Plan: docs/planes/combustibles/PLAN.md · Fase 6 · D3/D4/D8.
-- REQUIERE: 01_esquema.sql + 02_funciones.sql aplicados, y el módulo de
--           recepciones/extracciones vivo (`fn_registrar_recepcion_con_inventario`,
--           `fn_completar_recepcion_operacion`, `fn_crear_extraccion_con_movimiento_v2`).
--
--   fn_combustible_recibir_mas      · recepción libre + stock + fila 'recepcion'
--   fn_combustible_registrar_merma  · extracción con motivo «Merma» + fila 'merma'
--   fn_combustible_asignar_inicial  · fila 'inicial' (no mueve stock real)
--
-- ----------------------------------------------------------------------------
-- CAMINO IMPLEMENTADO: REUTILIZACIÓN TRANSACCIONAL (NO se usó el fallback con
-- `p_id_operacion` obligatorio para «recibir más»).
--
-- Verificado contra el VIVO de `newa` (qhprswhhfasrikhawjoz) antes de escribir:
--
--  · `fn_registrar_recepcion_con_inventario(text,bigint,numeric,integer,text,
--    jsonb,text,uuid,text,bigint,numeric,boolean)` es VOLATILE y SECURITY
--    INVOKER. NO hace COMMIT ni transacción autónoma, y convierte sus errores
--    en JSON (`status:'error'`, con `id_operacion_parcial`). Se puede componer
--    dentro de nuestra transacción: si devuelve algo distinto de 'success'
--    esta RPC lanza excepción y se revierte TODO (su bloque EXCEPTION ya
--    revierte lo suyo, así que tampoco quedan recepciones huérfanas).
--
--  · Esa función crea la recepción en estado 1 (pendiente) y NO mueve stock:
--    el inventario entra al COMPLETAR. Por eso, para que «recibir más» mueva
--    recibido y stock real en la misma proporción (checklist de la fase 6),
--    esta RPC llama acto seguido a `fn_completar_recepcion_operacion`
--    (SECURITY DEFINER, composable, devuelve JSON con `success`) DENTRO DE LA
--    MISMA TRANSACCIÓN. Si la contabilización falla, lanza y se revierte la
--    recepción completa: nunca un éxito a medias.
--
--  · `fn_crear_extraccion_con_movimiento_v2(text,bigint,bigint,text,jsonb,uuid)`
--    es SECURITY DEFINER, no hace COMMIT, exige `auth.uid()` y ya es
--    idempotente por `client_request_uuid` (tabla
--    `app_dat_extraccion_v2_solicitud`). Se invoca directo: la merma crea la
--    extracción que descuenta stock real y la fila del sub-libro en una sola
--    transacción. Se reutiliza la clave de idempotencia como
--    `client_request_uuid`, así el reintento tampoco puede duplicar la
--    extracción aunque la fila del sub-libro fallara.
--
--  · `p_id_operacion` (merma) se conserva por contrato. Con el camino
--    transaccional NO hace falta: si llega NULL la RPC crea la extracción; si
--    llega no NULL entra en MODO ADJUNTO (reparación): valida que la operación
--    sea de la tienda y una extracción/ajuste del producto, y solo escribe la
--    fila 'merma'. En ese modo NO se repite el guardia de existencia teórica
--    (el stock ya se movió); se documenta y se exige que no exista ya la fila
--    para no duplicar.
--
-- Notas de efectos observados (no son desviaciones, es el camino estándar):
--  · Completar la recepción pasa por los triggers normales de estado 2. El
--    trigger de gasto (`fn_registrar_gasto_por_recepcion`) solo actúa si el
--    tipo de operación se llama literalmente 'compra'; el motivo «Compra» de
--    `app_nom_motivo_recepcion` apunta al tipo 1 («Recepcion»), así que no
--    genera gasto. No se toca el fondo de inversión (p_id_inversion NULL).
--  · El costo promedio de la presentación base NO se actualiza aquí: en `newa`
--    `fn_completar_recepcion_operacion` no llama al actualizador de costo
--    (eso vive en el parche `fn_completar_recepcion_operacion_precio_costo.sql`,
--    fuera del alcance de la fase 6). El `precio_unitario` sí queda en la
--    línea de recepción.
--
-- Aditiva e idempotente. ROLLBACK: 04_acciones_rollback.sql
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 0) Preflight: sin dependencias no se intenta nada
-- ---------------------------------------------------------------------------
DO $$
BEGIN
    IF to_regclass('public.fdi_dat_combustible_movimiento') IS NULL
       OR to_regclass('public.fdi_dat_combustible_venta') IS NULL THEN
        RAISE EXCEPTION 'Falta el sub-libro de combustible (aplique 01_esquema.sql)';
    END IF;
    IF to_regprocedure('public.fn_combustible_normalizar(text)') IS NULL
       OR to_regprocedure('public.fn_combustible_asignacion_fifo(bigint,bigint,date,date)') IS NULL THEN
        RAISE EXCEPTION 'Faltan funciones de lectura de combustible (aplique 02_funciones.sql)';
    END IF;
    IF to_regprocedure('public.fn_user_is_gerente_or_superadmin(bigint)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_user_is_gerente_or_superadmin';
    END IF;
    IF to_regclass('public.app_dat_dueno') IS NULL THEN
        RAISE EXCEPTION 'Falta app_dat_dueno: la RPC no puede incluir al dueño';
    END IF;
    IF to_regclass('public.app_nom_motivo_recepcion') IS NULL THEN
        RAISE EXCEPTION 'Falta app_nom_motivo_recepcion';
    END IF;
    IF to_regprocedure('public.fn_registrar_recepcion_con_inventario(text,bigint,numeric,integer,text,jsonb,text,uuid,text,bigint,numeric,boolean)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_registrar_recepcion_con_inventario con la firma esperada (12 args)';
    END IF;
    IF to_regprocedure('public.fn_completar_recepcion_operacion(bigint,uuid,text)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_completar_recepcion_operacion(bigint,uuid,text)';
    END IF;
    IF to_regprocedure('public.fn_crear_extraccion_con_movimiento_v2(text,bigint,bigint,text,jsonb,uuid)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_crear_extraccion_con_movimiento_v2 con la firma esperada (6 args)';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.app_nom_motivo_extraccion m
                    WHERE lower(btrim(m.denominacion)) IN ('merma', 'merma / daño')) THEN
        RAISE EXCEPTION 'Falta el motivo de extracción «Merma» (aplique 01_esquema.sql)';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- 1) La existencia inicial se asigna UNA sola vez por (tienda, producto, isotanque)
--    Índice único parcial: garantía real ante concurrencia; la RPC además da
--    un error legible antes de intentar el INSERT.
-- ---------------------------------------------------------------------------
CREATE UNIQUE INDEX IF NOT EXISTS uq_combustible_mov_inicial
    ON public.fdi_dat_combustible_movimiento (id_tienda, id_producto, isotanque)
    WHERE tipo = 'inicial';

COMMENT ON INDEX public.uq_combustible_mov_inicial
    IS 'Una sola existencia inicial por (id_tienda, id_producto, isotanque). Cerrar un descuadre posterior se hace con merma, no con otra inicial.';

-- ===========================================================================
-- 2) RECIBIR MÁS — recepción libre de combustible en una sola transacción
-- ===========================================================================
CREATE OR REPLACE FUNCTION public.fn_combustible_recibir_mas(
    p_id_tienda        bigint,
    p_id_producto      bigint,
    p_isotanque        text,
    p_cantidad         numeric,
    p_precio_unitario  numeric DEFAULT NULL,
    p_id_ubicacion     bigint  DEFAULT NULL,
    p_nota             text    DEFAULT NULL,
    p_idempotency_key  uuid    DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_uid          uuid := auth.uid();
    v_iso          text := public.fn_combustible_normalizar(p_isotanque);
    v_producto     text;
    v_es_comb      boolean;
    v_ubicacion    bigint := p_id_ubicacion;
    v_presentacion bigint;
    v_motivo       integer;
    v_existente    public.fdi_dat_combustible_movimiento%ROWTYPE;
    v_recepcion    jsonb;
    v_completado   jsonb;
    v_id_operacion bigint;
    v_id_movimiento bigint;
    v_nota         text := NULLIF(btrim(COALESCE(p_nota, '')), '');
BEGIN
    -- ---------------------------------------------------------------- permisos
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Se requiere un usuario autenticado'
            USING ERRCODE = '42501';
    END IF;

    IF NOT (COALESCE(public.fn_user_is_gerente_or_superadmin(p_id_tienda), false)
            OR EXISTS (SELECT 1 FROM public.app_dat_dueno d
                        WHERE d.uuid = v_uid AND d.id_tienda = p_id_tienda)) THEN
        RAISE EXCEPTION 'Solo el dueño, un gerente o un superadmin puede recibir combustible en la tienda %', p_id_tienda
            USING ERRCODE = '42501';
    END IF;

    -- ------------------------------------------------------------ idempotencia
    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'IDEMPOTENCY_KEY_REQUERIDA: la clave de idempotencia es obligatoria'
            USING ERRCODE = '22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key::text, 0));

    SELECT * INTO v_existente
      FROM public.fdi_dat_combustible_movimiento m
     WHERE m.idempotency_key = p_idempotency_key;

    IF FOUND THEN
        -- Misma clave ⇒ misma respuesta. Si la clave se reusó con otro payload
        -- (como en fn_fdi_compra_crear) se rechaza en vez de mentir.
        IF v_existente.tipo <> 'recepcion'
           OR v_existente.id_tienda <> p_id_tienda
           OR v_existente.id_producto <> p_id_producto
           OR v_existente.cantidad <> p_cantidad
           OR (v_iso IS NOT NULL AND v_existente.isotanque <> v_iso) THEN
            RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED: la clave % ya se usó con otra recepción de combustible', p_idempotency_key
                USING ERRCODE = '22023';
        END IF;

        RETURN jsonb_build_object(
            'status',           'ok',
            'idempotent_replay', true,
            'id_movimiento',    v_existente.id,
            'id_operacion',     v_existente.id_operacion,
            'id_tienda',        v_existente.id_tienda,
            'id_producto',      v_existente.id_producto,
            'isotanque',        v_existente.isotanque,
            'tipo',             v_existente.tipo,
            'cantidad',         v_existente.cantidad,
            'mensaje',          'Recepción ya registrada con esa clave: no se duplicó nada'
        );
    END IF;

    -- ------------------------------------------------------------ validaciones
    IF p_cantidad IS NULL OR p_cantidad <= 0 THEN
        RAISE EXCEPTION 'CANTIDAD_INVALIDA: la cantidad a recibir debe ser mayor que cero'
            USING ERRCODE = '22023';
    END IF;

    IF v_iso IS NULL THEN
        RAISE EXCEPTION 'ISOTANQUE_REQUERIDO: indique el isotanque de destino'
            USING ERRCODE = '22023';
    END IF;

    IF v_iso = 'SIN ASIGNAR' THEN
        RAISE EXCEPTION 'ISOTANQUE_INVALIDO: «SIN ASIGNAR» es el comodín de lectura del FIFO, no un isotanque real'
            USING ERRCODE = '22023';
    END IF;

    SELECT COALESCE(p.es_combustible, false), p.denominacion
      INTO v_es_comb, v_producto
      FROM public.app_dat_producto p
     WHERE p.id = p_id_producto
       AND p.id_tienda = p_id_tienda
       AND p.deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ENCONTRADO: el producto % no existe en la tienda % o está eliminado',
            p_id_producto, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    IF NOT v_es_comb THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ES_COMBUSTIBLE: el producto % (%) no está marcado como combustible',
            p_id_producto, v_producto
            USING ERRCODE = '22023';
    END IF;

    IF p_precio_unitario IS NOT NULL AND p_precio_unitario < 0 THEN
        RAISE EXCEPTION 'PRECIO_INVALIDO: el precio unitario no puede ser negativo'
            USING ERRCODE = '22023';
    END IF;

    -- Ubicación: la indicada, o la de más stock del producto, o la primera del
    -- almacén (una primera recepción puede ir a una ubicación vacía).
    IF v_ubicacion IS NOT NULL THEN
        PERFORM 1
           FROM public.app_dat_layout_almacen la
           JOIN public.app_dat_almacen al ON al.id = la.id_almacen
          WHERE la.id = v_ubicacion
            AND la.deleted_at IS NULL
            AND al.deleted_at IS NULL
            AND al.id_tienda = p_id_tienda;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'UBICACION_INVALIDA: la ubicación % no pertenece a la tienda %',
                p_id_ubicacion, p_id_tienda
                USING ERRCODE = '22023';
        END IF;
    ELSE
        SELECT ip.id_ubicacion
          INTO v_ubicacion
          FROM public.app_dat_inventario_productos ip
          JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
          JOIN public.app_dat_almacen al ON al.id = la.id_almacen
         WHERE ip.id_producto = p_id_producto
           AND al.id_tienda = p_id_tienda
           AND al.deleted_at IS NULL
           AND la.deleted_at IS NULL
           AND ip.id = (SELECT max(ip2.id)
                          FROM public.app_dat_inventario_productos ip2
                         WHERE ip2.id_producto = ip.id_producto
                           AND COALESCE(ip2.id_variante, 0) = COALESCE(ip.id_variante, 0)
                           AND COALESCE(ip2.id_opcion_variante, 0) = COALESCE(ip.id_opcion_variante, 0)
                           AND COALESCE(ip2.id_presentacion, 0) = COALESCE(ip.id_presentacion, 0)
                           AND COALESCE(ip2.id_ubicacion, 0) = COALESCE(ip.id_ubicacion, 0))
         ORDER BY ip.cantidad_final DESC, ip.id_ubicacion
         LIMIT 1;

        IF v_ubicacion IS NULL THEN
            SELECT la.id
              INTO v_ubicacion
              FROM public.app_dat_layout_almacen la
              JOIN public.app_dat_almacen al ON al.id = la.id_almacen
             WHERE al.id_tienda = p_id_tienda
               AND al.deleted_at IS NULL
               AND la.deleted_at IS NULL
             ORDER BY la.id
             LIMIT 1;
        END IF;

        IF v_ubicacion IS NULL THEN
            RAISE EXCEPTION 'UBICACION_INVALIDA: la tienda % no tiene ubicaciones de almacén vivas', p_id_tienda
                USING ERRCODE = '22023';
        END IF;
    END IF;

    -- Presentación base: el stock del sub-libro y la recepción hablan en unidades base.
    SELECT pp.id
      INTO v_presentacion
      FROM public.app_dat_producto_presentacion pp
     WHERE pp.id_producto = p_id_producto
       AND pp.es_base = true
     ORDER BY pp.id
     LIMIT 1;

    IF v_presentacion IS NULL THEN
        RAISE EXCEPTION 'PRODUCTO_SIN_PRESENTACION: el producto % no tiene presentación base', p_id_producto
            USING ERRCODE = '22023';
    END IF;

    -- Motivo de recepción por denominación («Compra»), nunca por id fijo; el
    -- motivo 2 (Transferencia) está excluido porque no actualiza costo.
    SELECT m.id
      INTO v_motivo
      FROM public.app_nom_motivo_recepcion m
     WHERE lower(btrim(m.denominacion)) = 'compra'
     ORDER BY m.id
     LIMIT 1;

    IF v_motivo IS NULL THEN
        SELECT m.id
          INTO v_motivo
          FROM public.app_nom_motivo_recepcion m
         WHERE m.id NOT IN (
                   SELECT m2.id FROM public.app_nom_motivo_recepcion m2
                    WHERE lower(btrim(m2.denominacion)) LIKE '%transferencia%')
         ORDER BY m.id
         LIMIT 1;
    END IF;

    IF v_motivo IS NULL THEN
        RAISE EXCEPTION 'MOTIVO_RECEPCION_NO_DISPONIBLE: no hay motivo de recepción utilizable en app_nom_motivo_recepcion'
            USING ERRCODE = '55000';
    END IF;

    -- ------------------------------------------------- recepción + inventario
    v_recepcion := public.fn_registrar_recepcion_con_inventario(
        p_entregado_por   := NULL,
        p_id_tienda       := p_id_tienda,
        p_monto_total     := NULL,
        p_motivo          := v_motivo,
        p_observaciones   := v_nota,
        p_productos       := jsonb_build_array(jsonb_build_object(
                                 'id_producto',     p_id_producto,
                                 'id_ubicacion',    v_ubicacion,
                                 'id_presentacion', v_presentacion,
                                 'cantidad',        p_cantidad,
                                 'precio_unitario', p_precio_unitario)),
        p_recibido_por    := NULL,
        p_uuid            := v_uid,
        p_moneda_factura  := 'USD',
        p_id_inversion    := NULL
    );

    IF COALESCE(v_recepcion->>'status', '') <> 'success' THEN
        RAISE EXCEPTION 'RECEPCION_FALLIDA: %',
            COALESCE(v_recepcion->>'message', 'no se pudo crear la recepción')
            USING ERRCODE = 'P0001',
                  DETAIL  = v_recepcion::text;
    END IF;

    v_id_operacion := NULLIF(v_recepcion->>'id_operacion', '')::bigint;

    IF v_id_operacion IS NULL THEN
        RAISE EXCEPTION 'RECEPCION_FALLIDA: la recepción no devolvió id_operacion'
            USING ERRCODE = 'P0001',
                  DETAIL  = v_recepcion::text;
    END IF;

    -- Misma transacción: el stock (y el costo de la línea) entran ahora o no entra nada.
    v_completado := public.fn_completar_recepcion_operacion(
        p_id_operacion := v_id_operacion,
        p_uuid_usuario := v_uid,
        p_comentario   := 'Recepción de combustible por isotanque ' || v_iso
    );

    IF NOT COALESCE((v_completado->>'success')::boolean, false) THEN
        RAISE EXCEPTION 'RECEPCION_INVENTARIO_FALLIDO: %',
            COALESCE(v_completado->>'message', 'no se pudo contabilizar el inventario de la recepción')
            USING ERRCODE = 'P0001',
                  DETAIL  = v_completado::text;
    END IF;

    -- ------------------------------------------------- fila del sub-libro
    INSERT INTO public.fdi_dat_combustible_movimiento (
        id_tienda, id_producto, isotanque, tipo, cantidad,
        id_operacion, id_compra_linea, nota, created_by, idempotency_key
    ) VALUES (
        p_id_tienda, p_id_producto, v_iso, 'recepcion', p_cantidad,
        v_id_operacion, NULL, v_nota, v_uid, p_idempotency_key
    )
    RETURNING id INTO v_id_movimiento;

    RETURN jsonb_build_object(
        'status',           'ok',
        'idempotent_replay', false,
        'id_movimiento',    v_id_movimiento,
        'id_operacion',     v_id_operacion,
        'id_tienda',        p_id_tienda,
        'id_producto',      p_id_producto,
        'isotanque',        v_iso,
        'tipo',             'recepcion',
        'cantidad',         p_cantidad,
        'mensaje',          'Recepción registrada, inventario contabilizado y sub-libro del isotanque actualizado'
    );
END;
$function$;

COMMENT ON FUNCTION public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)
    IS '«Recibir más» de un isotanque: recepción libre + contabilización de inventario + fila tipo=recepcion del sub-libro, todo en UNA transacción (reutiliza fn_registrar_recepcion_con_inventario y fn_completar_recepcion_operacion). Idempotente por p_idempotency_key. Solo dueño/gerente/superadmin.';

-- ===========================================================================
-- 3) MERMAR — extracción con motivo «Merma» + fila tipo='merma'
-- ===========================================================================
CREATE OR REPLACE FUNCTION public.fn_combustible_registrar_merma(
    p_id_tienda        bigint,
    p_id_producto      bigint,
    p_isotanque        text,
    p_cantidad         numeric,
    p_motivo           text   DEFAULT NULL,
    p_id_operacion     bigint DEFAULT NULL,
    p_nota             text   DEFAULT NULL,
    p_idempotency_key  uuid   DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_uid            uuid := auth.uid();
    v_iso            text := public.fn_combustible_normalizar(p_isotanque);
    v_producto       text;
    v_es_comb        boolean;
    v_motivo_id      bigint;
    v_motivo_nombre  text;
    v_existente      public.fdi_dat_combustible_movimiento%ROWTYPE;
    v_existencia     numeric := 0;
    v_vendido        numeric := 0;
    v_stock_total    numeric := 0;
    v_stock_tanques  jsonb := '[]'::jsonb;
    v_presentacion   bigint;
    v_pendiente      numeric;
    v_lineas         jsonb := '[]'::jsonb;
    v_fila           record;
    v_extraccion     jsonb;
    v_id_operacion   bigint;
    v_id_movimiento  bigint;
    v_autorizado_por text;
    v_nota           text := NULLIF(btrim(COALESCE(p_nota, '')), '');
    v_atribucion     jsonb;
BEGIN
    -- ---------------------------------------------------------------- permisos
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Se requiere un usuario autenticado'
            USING ERRCODE = '42501';
    END IF;

    IF NOT (COALESCE(public.fn_user_is_gerente_or_superadmin(p_id_tienda), false)
            OR EXISTS (SELECT 1 FROM public.app_dat_dueno d
                        WHERE d.uuid = v_uid AND d.id_tienda = p_id_tienda)) THEN
        RAISE EXCEPTION 'Solo el dueño, un gerente o un superadmin puede mermar combustible en la tienda %', p_id_tienda
            USING ERRCODE = '42501';
    END IF;

    -- ------------------------------------------------------------ idempotencia
    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'IDEMPOTENCY_KEY_REQUERIDA: la clave de idempotencia es obligatoria'
            USING ERRCODE = '22023';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key::text, 0));

    SELECT * INTO v_existente
      FROM public.fdi_dat_combustible_movimiento m
     WHERE m.idempotency_key = p_idempotency_key;

    IF FOUND THEN
        -- Sin isotanque la merma se reparte FIFO: la clave cubre la operación
        -- entera, no una sola fila.
        IF v_iso IS NULL THEN
            SELECT COALESCE(sum(x.cantidad), 0)
              INTO v_existencia
              FROM public.fdi_dat_combustible_movimiento x
             WHERE x.id_operacion = v_existente.id_operacion
               AND x.tipo = 'merma'
               AND x.id_producto = p_id_producto;

            IF v_existente.tipo <> 'merma'
               OR v_existente.id_tienda <> p_id_tienda
               OR v_existente.id_producto <> p_id_producto
               OR v_existencia <> p_cantidad THEN
                RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED: la clave % ya se usó con otra merma de combustible', p_idempotency_key
                    USING ERRCODE = '22023';
            END IF;

            SELECT COALESCE(jsonb_agg(jsonb_build_object(
                       'isotanque', x.isotanque,
                       'cantidad',  x.cantidad
                   ) ORDER BY x.id), '[]'::jsonb)
              INTO v_atribucion
              FROM public.fdi_dat_combustible_movimiento x
             WHERE x.id_operacion = v_existente.id_operacion
               AND x.tipo = 'merma'
               AND x.id_producto = p_id_producto;

            RETURN jsonb_build_object(
                'status',            'ok',
                'idempotent_replay', true,
                'id_movimiento',     v_existente.id,
                'id_operacion',      v_existente.id_operacion,
                'id_tienda',         v_existente.id_tienda,
                'id_producto',       v_existente.id_producto,
                'cantidad',          p_cantidad,
                'atribucion',        v_atribucion,
                'tipo',              'merma',
                'mensaje',           'Merma ya registrada con esa clave: no se duplicó nada'
            );
        END IF;

        IF v_existente.tipo <> 'merma'
           OR v_existente.id_tienda <> p_id_tienda
           OR v_existente.id_producto <> p_id_producto
           OR v_existente.cantidad <> p_cantidad
           OR (v_iso IS NOT NULL AND v_existente.isotanque <> v_iso) THEN
            RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED: la clave % ya se usó con otra merma de combustible', p_idempotency_key
                USING ERRCODE = '22023';
        END IF;

        SELECT m.denominacion
          INTO v_motivo_nombre
          FROM public.app_dat_operacion_extraccion oe
          JOIN public.app_nom_motivo_extraccion m ON m.id = oe.id_motivo_operacion
         WHERE oe.id_operacion = v_existente.id_operacion;

        RETURN jsonb_build_object(
            'status',           'ok',
            'idempotent_replay', true,
            'id_movimiento',    v_existente.id,
            'id_operacion',     v_existente.id_operacion,
            'id_tienda',        v_existente.id_tienda,
            'id_producto',      v_existente.id_producto,
            'isotanque',        v_existente.isotanque,
            'tipo',             v_existente.tipo,
            'cantidad',         v_existente.cantidad,
            'motivo',           v_motivo_nombre,
            'mensaje',          'Merma ya registrada con esa clave: no se duplicó nada'
        );
    END IF;

    -- ------------------------------------------------------------ validaciones
    IF p_cantidad IS NULL OR p_cantidad <= 0 THEN
        RAISE EXCEPTION 'CANTIDAD_INVALIDA: la cantidad a mermar debe ser mayor que cero'
            USING ERRCODE = '22023';
    END IF;

    -- Sin isotanque: la extracción se anota en el producto y el reparto
    -- FIFO (el mismo de las ventas) elige el tanque que se está consumiendo.
    IF v_iso = 'SIN ASIGNAR' THEN
        RAISE EXCEPTION 'ISOTANQUE_INVALIDO: «SIN ASIGNAR» es el comodín de lectura del FIFO, no un isotanque real'
            USING ERRCODE = '22023';
    END IF;

    SELECT COALESCE(p.es_combustible, false), p.denominacion
      INTO v_es_comb, v_producto
      FROM public.app_dat_producto p
     WHERE p.id = p_id_producto
       AND p.id_tienda = p_id_tienda
       AND p.deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ENCONTRADO: el producto % no existe en la tienda % o está eliminado',
            p_id_producto, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    IF NOT v_es_comb THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ES_COMBUSTIBLE: el producto % (%) no está marcado como combustible',
            p_id_producto, v_producto
            USING ERRCODE = '22023';
    END IF;

    -- Motivo por DENOMINACIÓN, nunca por id fijo (D3).
    SELECT m.id, m.denominacion
      INTO v_motivo_id, v_motivo_nombre
      FROM public.app_nom_motivo_extraccion m
     WHERE lower(btrim(m.denominacion)) IN ('merma', 'merma / daño')
     ORDER BY m.id
     LIMIT 1;

    IF v_motivo_id IS NULL THEN
        RAISE EXCEPTION 'MOTIVO_MERMA_NO_DISPONIBLE: falta el motivo «Merma» en app_nom_motivo_extraccion'
            USING ERRCODE = '55000';
    END IF;

    -- Solo el motivo agregable. Un texto libre no se puede sumar (D3).
    IF NULLIF(btrim(COALESCE(p_motivo, '')), '') IS NOT NULL
       AND lower(btrim(p_motivo)) NOT IN ('merma', 'merma / daño') THEN
        RAISE EXCEPTION 'MOTIVO_NO_SOPORTADO: la merma de combustible solo admite el motivo «Merma» (recibido: %)', p_motivo
            USING ERRCODE = '22023';
    END IF;

    -- ---------------------------------------------------------------------------
    -- MODO ADJUNTO (reparación): la extracción/ajuste ya existe y solo falta la
    -- fila del sub-libro. No se repite el guardia de existencia teórica porque el
    -- stock ya se movió; se valida la operación y que no esté ya registrada.
    -- ---------------------------------------------------------------------------
    IF p_id_operacion IS NOT NULL THEN
        PERFORM 1
           FROM public.app_dat_operaciones o
          WHERE o.id = p_id_operacion
            AND o.id_tienda = p_id_tienda;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'ID_OPERACION_INVALIDA: la operación % no existe en la tienda %',
                p_id_operacion, p_id_tienda
                USING ERRCODE = '22023';
        END IF;

        IF EXISTS (SELECT 1 FROM public.app_dat_operacion_extraccion oe
                    WHERE oe.id_operacion = p_id_operacion) THEN
            PERFORM 1
               FROM public.app_dat_extraccion_productos ep
              WHERE ep.id_operacion = p_id_operacion
                AND ep.id_producto = p_id_producto;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'ID_OPERACION_INVALIDA: la extracción % no incluye el producto %',
                    p_id_operacion, p_id_producto
                    USING ERRCODE = '22023';
            END IF;
        ELSIF NOT EXISTS (SELECT 1 FROM public.app_dat_ajuste_inventario a
                           WHERE a.id_operacion = p_id_operacion
                             AND a.id_producto = p_id_producto) THEN
            RAISE EXCEPTION 'ID_OPERACION_INVALIDA: la operación % no es una extracción ni un ajuste del producto %',
                p_id_operacion, p_id_producto
                USING ERRCODE = '22023';
        END IF;

        IF EXISTS (SELECT 1 FROM public.fdi_dat_combustible_movimiento m
                    WHERE m.id_operacion = p_id_operacion
                      AND m.id_producto = p_id_producto
                      AND m.isotanque = v_iso
                      AND m.tipo = 'merma') THEN
            RAISE EXCEPTION 'MERMA_YA_REGISTRADA: la operación % ya tiene una merma del isotanque %',
                p_id_operacion, v_iso
                USING ERRCODE = 'P0001';
        END IF;

        INSERT INTO public.fdi_dat_combustible_movimiento (
            id_tienda, id_producto, isotanque, tipo, cantidad,
            id_operacion, id_compra_linea, nota, created_by, idempotency_key
        ) VALUES (
            p_id_tienda, p_id_producto, v_iso, 'merma', p_cantidad,
            p_id_operacion, NULL, v_nota, v_uid, p_idempotency_key
        )
        RETURNING id INTO v_id_movimiento;

        RETURN jsonb_build_object(
            'status',           'ok',
            'idempotent_replay', false,
            'id_movimiento',    v_id_movimiento,
            'id_operacion',     p_id_operacion,
            'id_tienda',        p_id_tienda,
            'id_producto',      p_id_producto,
            'isotanque',        v_iso,
            'tipo',             'merma',
            'cantidad',         p_cantidad,
            'motivo',           v_motivo_nombre,
            'mensaje',          'Merma adjuntada al sub-libro del isotanque (la extracción ya existía)'
        );
    END IF;

    -- ---------------------------------------------------------------------------
    -- CAMINO NORMAL: existencia teórica + extracción + sub-libro en una transacción
    -- ---------------------------------------------------------------------------

    -- Con isotanque explícito se valida ese tanque. Sin él, el reparto FIFO
    -- de la extracción (fn_combustible_atribuir_merma_fifo) hace la misma
    -- comprobación y revierte todo si no alcanza.
    IF v_iso IS NOT NULL THEN
    -- Existencia teórica con las MISMAS reglas que fn_combustible_resumen:
    -- inicial + recepciones vigentes − mermas − vendido asignado FIFO a este
    -- isotanque. (Las recepciones canceladas/devueltas —último estado 3/4— no
    -- suman; las filas no se borran.)
    SELECT COALESCE(sum(
               CASE m.tipo
                   WHEN 'inicial' THEN m.cantidad
                   WHEN 'merma'   THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4)
                                              THEN 0 ELSE -m.cantidad END
                   WHEN 'recepcion' THEN CASE WHEN COALESCE(e.ultimo_estado, 0) IN (3, 4)
                                              THEN 0 ELSE m.cantidad END
                   ELSE 0
               END), 0)
      INTO v_existencia
      FROM public.fdi_dat_combustible_movimiento m
      LEFT JOIN LATERAL (
            SELECT eo.estado AS ultimo_estado
              FROM public.app_dat_estado_operacion eo
             WHERE eo.id_operacion = m.id_operacion
             ORDER BY eo.id DESC
             LIMIT 1
      ) e ON true
     WHERE m.id_tienda = p_id_tienda
       AND m.id_producto = p_id_producto
       AND m.isotanque = v_iso;

    SELECT COALESCE(sum(f.cantidad), 0)
      INTO v_vendido
      FROM public.fn_combustible_asignacion_fifo(p_id_tienda, p_id_producto, NULL, NULL) f
     WHERE f.isotanque = v_iso;

    v_existencia := v_existencia - v_vendido;

    IF p_cantidad > v_existencia THEN
        RAISE EXCEPTION 'MERMA_EXCEDE_EXISTENCIA: la merma de % excede la existencia teórica disponible de % en el isotanque %',
            p_cantidad, GREATEST(v_existencia, 0), v_iso
            USING ERRCODE = 'P0001';
    END IF;
    END IF;

    -- Stock real por ubicación (mismo criterio que fn_combustible_resumen: la
    -- última fila del ledger por producto/variante/opción/presentación/ubicación).
    WITH ultimo AS (
        SELECT ip.id_ubicacion, ip.cantidad_final
          FROM public.app_dat_inventario_productos ip
          JOIN public.app_dat_layout_almacen la ON la.id = ip.id_ubicacion
          JOIN public.app_dat_almacen al ON al.id = la.id_almacen
         WHERE ip.id_producto = p_id_producto
           AND al.id_tienda = p_id_tienda
           AND al.deleted_at IS NULL
           AND la.deleted_at IS NULL
           AND ip.id = (SELECT max(ip2.id)
                          FROM public.app_dat_inventario_productos ip2
                         WHERE ip2.id_producto = ip.id_producto
                           AND COALESCE(ip2.id_variante, 0) = COALESCE(ip.id_variante, 0)
                           AND COALESCE(ip2.id_opcion_variante, 0) = COALESCE(ip.id_opcion_variante, 0)
                           AND COALESCE(ip2.id_presentacion, 0) = COALESCE(ip.id_presentacion, 0)
                           AND COALESCE(ip2.id_ubicacion, 0) = COALESCE(ip.id_ubicacion, 0))
    )
    SELECT COALESCE(sum(u.cantidad_final), 0),
           COALESCE(jsonb_agg(jsonb_build_object(
                        'id_ubicacion', u.id_ubicacion,
                        'cantidad',     u.cantidad_final)
                    ORDER BY u.cantidad_final DESC, u.id_ubicacion), '[]'::jsonb)
      INTO v_stock_total, v_stock_tanques
      FROM ultimo u
     WHERE u.cantidad_final > 0;

    IF v_stock_total < p_cantidad THEN
        RAISE EXCEPTION 'MERMA_EXCEDE_STOCK: la merma de % excede el stock real disponible de % en los almacenes de la tienda (hay descuadre con el sub-libro)',
            p_cantidad, GREATEST(v_stock_total, 0)
            USING ERRCODE = 'P0001';
    END IF;

    SELECT pp.id
      INTO v_presentacion
      FROM public.app_dat_producto_presentacion pp
     WHERE pp.id_producto = p_id_producto
       AND pp.es_base = true
     ORDER BY pp.id
     LIMIT 1;

    IF v_presentacion IS NULL THEN
        RAISE EXCEPTION 'PRODUCTO_SIN_PRESENTACION: el producto % no tiene presentación base', p_id_producto
            USING ERRCODE = '22023';
    END IF;

    -- Reparte la merma entre las ubicaciones con más stock (una línea por ubicación).
    v_pendiente := p_cantidad;
    FOR v_fila IN
        SELECT x.id_ubicacion, x.cantidad
          FROM jsonb_to_recordset(v_stock_tanques) AS x(id_ubicacion bigint, cantidad numeric)
         ORDER BY x.cantidad DESC, x.id_ubicacion
    LOOP
        EXIT WHEN v_pendiente <= 0;
        CONTINUE WHEN COALESCE(v_fila.cantidad, 0) <= 0;

        v_lineas := v_lineas || jsonb_build_object(
            'id_producto',     p_id_producto,
            'id_ubicacion',    v_fila.id_ubicacion,
            'id_presentacion', v_presentacion,
            'cantidad',        LEAST(v_fila.cantidad, v_pendiente));

        v_pendiente := v_pendiente - LEAST(v_fila.cantidad, v_pendiente);
    END LOOP;

    IF v_pendiente > 0 THEN
        RAISE EXCEPTION 'MERMA_EXCEDE_STOCK: no se pudo cubrir la merma de % con el stock disponible', p_cantidad
            USING ERRCODE = 'P0001';
    END IF;

    SELECT NULLIF(btrim(COALESCE(t.nombres, '') || ' ' || COALESCE(t.apellidos, '')), '')
      INTO v_autorizado_por
      FROM public.app_dat_trabajadores t
     WHERE t.uuid = v_uid
     LIMIT 1;

    v_autorizado_por := COALESCE(v_autorizado_por, 'Panel de combustibles');

    -- Extracción real (descuenta stock) en la misma transacción. La clave de
    -- idempotencia hace doble trabajo: clave del sub-libro y client_request_uuid
    -- de la solicitud de extracción v2. Con tanque explícito la extracción no
    -- reparte: este camino escribe la fila. Sin tanque, la extracción atribuye
    -- por FIFO.
    IF v_iso IS NOT NULL THEN
        PERFORM set_config('ventiq.merma_tanque_explicito', '1', true);
    END IF;

    v_extraccion := public.fn_crear_extraccion_con_movimiento_v2(
        p_autorizado_por      := v_autorizado_por,
        p_id_motivo_operacion := v_motivo_id,
        p_id_tienda           := p_id_tienda,
        p_observaciones       := COALESCE(v_nota,
                                          CASE WHEN v_iso IS NULL
                                               THEN 'Merma de combustible atribuida por orden de llegada'
                                               ELSE 'Merma de combustible por isotanque ' || v_iso END),
        p_productos           := v_lineas,
        p_client_request_uuid := p_idempotency_key
    );

    IF COALESCE(v_extraccion->>'status', '') <> 'success' THEN
        RAISE EXCEPTION 'EXTRACCION_FALLIDA: %',
            COALESCE(v_extraccion->>'message', 'no se pudo registrar la extracción de la merma')
            USING ERRCODE = 'P0001',
                  DETAIL  = v_extraccion::text;
    END IF;

    v_id_operacion := NULLIF(v_extraccion->>'id_operacion', '')::bigint;

    IF v_id_operacion IS NULL THEN
        RAISE EXCEPTION 'EXTRACCION_FALLIDA: la extracción no devolvió id_operacion'
            USING ERRCODE = 'P0001',
                  DETAIL  = v_extraccion::text;
    END IF;

    IF v_iso IS NULL THEN
        UPDATE public.fdi_dat_combustible_movimiento m
           SET idempotency_key = p_idempotency_key
         WHERE m.id = (
                SELECT x.id
                  FROM public.fdi_dat_combustible_movimiento x
                 WHERE x.id_operacion = v_id_operacion
                   AND x.tipo = 'merma'
                   AND x.id_producto = p_id_producto
                 ORDER BY x.id
                 LIMIT 1
               )
           AND m.idempotency_key IS NULL;

        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                   'isotanque', x.isotanque,
                   'cantidad',  x.cantidad
               ) ORDER BY x.id), '[]'::jsonb),
               min(x.id)
          INTO v_atribucion, v_id_movimiento
          FROM public.fdi_dat_combustible_movimiento x
         WHERE x.id_operacion = v_id_operacion
           AND x.tipo = 'merma'
           AND x.id_producto = p_id_producto;

        IF v_atribucion = '[]'::jsonb THEN
            RAISE EXCEPTION 'EXTRACCION_FALLIDA: la merma no quedó atribuida a ningún isotanque'
                USING ERRCODE = 'P0001';
        END IF;

        RETURN jsonb_build_object(
            'status',            'ok',
            'idempotent_replay', false,
            'id_movimiento',     v_id_movimiento,
            'id_operacion',      v_id_operacion,
            'id_tienda',         p_id_tienda,
            'id_producto',       p_id_producto,
            'cantidad',          p_cantidad,
            'atribucion',        v_atribucion,
            'tipo',              'merma',
            'motivo',            v_motivo_nombre,
            'mensaje',           'Merma registrada en el producto y atribuida por orden de llegada'
        );
    END IF;

    INSERT INTO public.fdi_dat_combustible_movimiento (
        id_tienda, id_producto, isotanque, tipo, cantidad,
        id_operacion, id_compra_linea, nota, created_by, idempotency_key
    ) VALUES (
        p_id_tienda, p_id_producto, v_iso, 'merma', p_cantidad,
        v_id_operacion, NULL, v_nota, v_uid, p_idempotency_key
    )
    RETURNING id INTO v_id_movimiento;

    RETURN jsonb_build_object(
        'status',           'ok',
        'idempotent_replay', false,
        'id_movimiento',    v_id_movimiento,
        'id_operacion',     v_id_operacion,
        'id_tienda',        p_id_tienda,
        'id_producto',      p_id_producto,
        'isotanque',        v_iso,
        'tipo',             'merma',
        'cantidad',         p_cantidad,
        'motivo',           v_motivo_nombre,
        'mensaje',          'Merma registrada: extracción contabilizada y sub-libro del isotanque actualizado'
    );
END;
$function$;

COMMENT ON FUNCTION public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)
    IS 'Merma de un isotanque: rechaza si deja la existencia teórica en negativo (MERMA_EXCEDE_EXISTENCIA), crea la extracción con el motivo resuelto por denominación «Merma» (nunca por id fijo) y escribe la fila tipo=merma, todo en UNA transacción. Con p_id_operacion no nula entra en modo adjunto (reparación) y solo escribe la fila. Idempotente por p_idempotency_key. Solo dueño/gerente/superadmin.';

-- ===========================================================================
-- 4) EXISTENCIA INICIAL — cerrar el descuadre histórico (NO mueve stock real)
-- ===========================================================================
CREATE OR REPLACE FUNCTION public.fn_combustible_asignar_inicial(
    p_id_tienda    bigint,
    p_id_producto  bigint,
    p_isotanque    text,
    p_cantidad     numeric,
    p_nota         text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_uid          uuid := auth.uid();
    v_iso          text := public.fn_combustible_normalizar(p_isotanque);
    v_producto     text;
    v_es_comb      boolean;
    v_existente    public.fdi_dat_combustible_movimiento%ROWTYPE;
    v_id_movimiento bigint;
    v_nota         text := NULLIF(btrim(COALESCE(p_nota, '')), '');
BEGIN
    -- ---------------------------------------------------------------- permisos
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Se requiere un usuario autenticado'
            USING ERRCODE = '42501';
    END IF;

    IF NOT (COALESCE(public.fn_user_is_gerente_or_superadmin(p_id_tienda), false)
            OR EXISTS (SELECT 1 FROM public.app_dat_dueno d
                        WHERE d.uuid = v_uid AND d.id_tienda = p_id_tienda)) THEN
        RAISE EXCEPTION 'Solo el dueño, un gerente o un superadmin puede asignar existencia inicial en la tienda %', p_id_tienda
            USING ERRCODE = '42501';
    END IF;

    -- ------------------------------------------------------------ validaciones
    IF p_cantidad IS NULL OR p_cantidad <= 0 THEN
        RAISE EXCEPTION 'CANTIDAD_INVALIDA: la existencia inicial debe ser mayor que cero'
            USING ERRCODE = '22023';
    END IF;

    IF v_iso IS NULL THEN
        RAISE EXCEPTION 'ISOTANQUE_REQUERIDO: indique el isotanque al que asigna la existencia inicial'
            USING ERRCODE = '22023';
    END IF;

    IF v_iso = 'SIN ASIGNAR' THEN
        RAISE EXCEPTION 'ISOTANQUE_INVALIDO: «SIN ASIGNAR» es el comodín de lectura del FIFO, no un isotanque real'
            USING ERRCODE = '22023';
    END IF;

    SELECT COALESCE(p.es_combustible, false), p.denominacion
      INTO v_es_comb, v_producto
      FROM public.app_dat_producto p
     WHERE p.id = p_id_producto
       AND p.id_tienda = p_id_tienda
       AND p.deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ENCONTRADO: el producto % no existe en la tienda % o está eliminado',
            p_id_producto, p_id_tienda
            USING ERRCODE = 'P0002';
    END IF;

    IF NOT v_es_comb THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ES_COMBUSTIBLE: el producto % (%) no está marcado como combustible',
            p_id_producto, v_producto
            USING ERRCODE = '22023';
    END IF;

    -- Una sola inicial por isotanque.
    SELECT * INTO v_existente
      FROM public.fdi_dat_combustible_movimiento m
     WHERE m.id_tienda = p_id_tienda
       AND m.id_producto = p_id_producto
       AND m.isotanque = v_iso
       AND m.tipo = 'inicial'
     LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'INICIAL_YA_ASIGNADA: el isotanque % del producto % ya tiene existencia inicial de % (para corregir use merma o un ajuste)',
            v_iso, p_id_producto, v_existente.cantidad
            USING ERRCODE = 'P0001';
    END IF;

    BEGIN
        INSERT INTO public.fdi_dat_combustible_movimiento (
            id_tienda, id_producto, isotanque, tipo, cantidad,
            id_operacion, id_compra_linea, nota, created_by, idempotency_key
        ) VALUES (
            p_id_tienda, p_id_producto, v_iso, 'inicial', p_cantidad,
            NULL, NULL, v_nota, v_uid, NULL
        )
        RETURNING id INTO v_id_movimiento;
    EXCEPTION
        WHEN unique_violation THEN
            RAISE EXCEPTION 'INICIAL_YA_ASIGNADA: el isotanque % del producto % ya tiene existencia inicial',
                v_iso, p_id_producto
                USING ERRCODE = 'P0001';
    END;

    RETURN jsonb_build_object(
        'status',           'ok',
        'id_movimiento',    v_id_movimiento,
        'id_operacion',     NULL,
        'id_tienda',        p_id_tienda,
        'id_producto',      p_id_producto,
        'isotanque',        v_iso,
        'tipo',             'inicial',
        'cantidad',         p_cantidad,
        'stock_movido',     false,
        'mensaje',          'Existencia inicial asignada al isotanque (no mueve stock real: atribuye el histórico)'
    );
END;
$function$;

COMMENT ON FUNCTION public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text)
    IS 'Asigna la existencia inicial de un isotanque (fila tipo=inicial). NO mueve stock real ni crea operación: solo atribuye al isotanque el stock histórico que ya existe, para cerrar el descuadre de una tienda que ya vendía combustible. Una sola vez por (tienda, producto, isotanque); si ya existe falla con INICIAL_YA_ASIGNADA. Solo dueño/gerente/superadmin.';

-- ---------------------------------------------------------------------------
-- 5) Permisos: cerrado a PUBLIC/anon, abierto a authenticated y service_role
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_combustible_asignar_inicial(bigint,bigint,text,numeric,text) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6) Verificación interna
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    v integer;
    v_def text;
BEGIN
    SELECT count(*) INTO v
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('fn_combustible_recibir_mas',
                         'fn_combustible_registrar_merma',
                         'fn_combustible_asignar_inicial');
    IF v <> 3 THEN
        RAISE EXCEPTION 'Se esperaban 3 funciones de acción de combustible y hay %', v;
    END IF;

    SELECT count(*) INTO v
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname IN ('fn_combustible_recibir_mas',
                         'fn_combustible_registrar_merma',
                         'fn_combustible_asignar_inicial')
       AND p.prosecdef
       AND p.proconfig IS NOT NULL
       AND 'search_path=public' = ANY (p.proconfig);
    IF v <> 3 THEN
        RAISE EXCEPTION 'Las 3 acciones deben ser SECURITY DEFINER con search_path = public (% de 3)', v;
    END IF;

    IF to_regclass('public.uq_combustible_mov_inicial') IS NULL THEN
        RAISE EXCEPTION 'Falta el índice único de existencia inicial';
    END IF;

    v_def := pg_get_functiondef('public.fn_combustible_recibir_mas(bigint,bigint,text,numeric,numeric,bigint,text,uuid)'::regprocedure);
    IF position('fn_registrar_recepcion_con_inventario' IN v_def) = 0
       OR position('fn_completar_recepcion_operacion' IN v_def) = 0 THEN
        RAISE EXCEPTION 'fn_combustible_recibir_mas debe reutilizar recepción + completado en una transacción';
    END IF;

    v_def := pg_get_functiondef('public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)'::regprocedure);
    IF position('fn_crear_extraccion_con_movimiento_v2' IN v_def) = 0 THEN
        RAISE EXCEPTION 'fn_combustible_registrar_merma debe crear la extracción con el camino existente';
    END IF;
    IF position('app_nom_motivo_extraccion' IN v_def) = 0
       OR position('denominacion' IN v_def) = 0 THEN
        RAISE EXCEPTION 'fn_combustible_registrar_merma debe resolver el motivo por denominación';
    END IF;
    IF position('fn_insertar_ajuste_inventario2' IN v_def) > 0 THEN
        RAISE EXCEPTION 'La merma no puede usar fn_insertar_ajuste_inventario2 (motivo libre, no agregable)';
    END IF;
    IF position('MERMA_EXCEDE_EXISTENCIA' IN v_def) = 0 THEN
        RAISE EXCEPTION 'fn_combustible_registrar_merma debe rechazar la merma que excede la existencia';
    END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;