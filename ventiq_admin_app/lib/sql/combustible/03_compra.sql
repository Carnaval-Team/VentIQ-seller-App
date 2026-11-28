-- ============================================================================
-- 03_compra.sql — Combustibles (fase 2): el isotanque viaja en la compra
--
-- Plan: docs/planes/combustibles/PLAN.md · Fase 2 · D1/D4.
-- REQUIERE: 01_esquema.sql aplicado.
--
-- Base: los CUERPOS VIVOS de `newa` (qhprswhhfasrikhawjoz), no el repo, para
-- no pisar versiones más nuevas:
--   · fn_fdi_compra_crear / _editar  ← lib/sql/compra/12_compra_contrato.sql
--   · fn_fdi_compra_detalle          ← lib/sql/compra/13e_detalle_valor_recibido.sql
--   · fn_fdi_compra_recepcion_pendiente ← lib/sql/compra/05a_compra_recepcion.sql
--   · fn_fdi_compra_vincular_recepcion  ← lib/sql/compra/13a_vincular_recepcion.sql
--
-- Cambios (NINGUNA firma cambia):
--   1. crear/editar: leen `v_linea->>'isotanque'`, lo normalizan y lo persisten.
--      Si el producto tiene es_combustible = true y el isotanque normalizado es
--      NULL ⇒ EXCEPTION 'ISOTANQUE_REQUERIDO: ...' con ERRCODE 22023.
--   2. detalle: cada línea del JSON devuelve `isotanque`.
--   3. recepcion_pendiente: cada línea devuelve `isotanque`.
--   4. vincular_recepcion: por cada línea recibida de producto combustible
--      escribe la fila `tipo='recepcion'` del sub-libro con el id_operacion y la
--      cantidad recibida. Idempotente por (id_operacion, id_compra_linea).
--      Una línea histórica sin isotanque NO bloquea la recepción: se cuenta en
--      `combustible_sin_isotanque` para que el cliente avise (fase 4).
--
-- ROLLBACK: 03_compra_rollback.sql (restaura los cuerpos previos, verbatim).
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 1) Crear
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_compra_crear(
    p_id_tienda bigint,
    p_id_proveedor bigint,
    p_numero_factura text,
    p_fecha_factura date,
    p_moneda_total text,
    p_tasa_factura numeric,
    p_lineas jsonb,
    p_ajustes jsonb DEFAULT '[]'::jsonb,
    p_modo_liquidacion text DEFAULT 'fondo'::text,
    p_politica_pago text DEFAULT 'al_pagar'::text,
    p_observacion text DEFAULT NULL::text,
    p_idempotency_key uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_moneda text := upper(btrim(coalesce(p_moneda_total, '')));
    v_tasa numeric := p_tasa_factura;
    v_numero bigint; v_id bigint; v_existe bigint;
    v_linea jsonb; v_ajuste jsonb; v_merc numeric := 0; v_cant numeric := 0; v_monto numeric;
    v_tipo bigint;
    v_n integer := 0; v_iso text; v_es_comb boolean;
BEGIN
    IF auth.uid() IS NOT NULL AND NOT COALESCE(public.fn_user_is_gerente_or_superadmin(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Solo gerente o superadmin' USING ERRCODE = '42501'; END IF;
    IF v_moneda NOT IN ('USD','CUP','EUR') THEN
        RAISE EXCEPTION 'Moneda inválida: %', p_moneda_total USING ERRCODE = '22023'; END IF;

    IF btrim(coalesce(p_numero_factura, '')) = '' THEN
        RAISE EXCEPTION 'El número de factura es obligatorio' USING ERRCODE = '22023'; END IF;

    -- Tasa: USD = 1; CUP = la configurada de la tienda; EUR exige explícita.
    IF v_tasa IS NULL THEN
        IF v_moneda = 'USD' THEN
            v_tasa := 1;
        ELSIF v_moneda = 'CUP' THEN
            v_tasa := public.fn_fdi_tasa_cup_por_usd_tienda(p_id_tienda);
            IF v_tasa IS NULL THEN
                RAISE EXCEPTION 'No hay tasa USD→CUP activa configurada para la tienda %; indique la tasa de la factura', p_id_tienda
                    USING ERRCODE = '22023';
            END IF;
        ELSE
            RAISE EXCEPTION 'Indique la tasa de la factura en % (no hay tasa automática para esa moneda)', v_moneda
                USING ERRCODE = '22023';
        END IF;
    END IF;
    IF v_tasa IS NULL OR v_tasa <= 0 THEN
        RAISE EXCEPTION 'La tasa de factura debe ser > 0' USING ERRCODE = '22023'; END IF;

    IF p_modo_liquidacion NOT IN ('fondo','inversores') THEN
        RAISE EXCEPTION 'Modo de liquidación inválido' USING ERRCODE = '22023'; END IF;
    IF p_politica_pago NOT IN ('al_pagar','por_recepcion') THEN
        RAISE EXCEPTION 'Política de pago inválida' USING ERRCODE = '22023'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.app_dat_proveedor WHERE id = p_id_proveedor AND idtienda = p_id_tienda) THEN
        RAISE EXCEPTION 'El proveedor % no pertenece a la tienda %', p_id_proveedor, p_id_tienda USING ERRCODE = '42501'; END IF;
    IF p_lineas IS NULL OR jsonb_typeof(p_lineas) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lineas) = 0 THEN
        RAISE EXCEPTION 'La compra necesita al menos una línea' USING ERRCODE = '22023'; END IF;

    IF p_idempotency_key IS NOT NULL THEN
        SELECT id INTO v_existe FROM public.fdi_dat_compra WHERE idempotency_key = p_idempotency_key;
        IF v_existe IS NOT NULL THEN
            RETURN jsonb_build_object('status','ok','id_compra',v_existe,'duplicada',true); END IF;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('fdi_compra_num:' || p_id_tienda, 0));
    SELECT COALESCE(max(numero_compra), 0) + 1 INTO v_numero
    FROM public.fdi_dat_compra WHERE id_tienda = p_id_tienda;

    INSERT INTO public.fdi_dat_compra (id_tienda, numero_compra, id_proveedor, numero_factura,
        fecha_factura, moneda_total, tasa_factura, modo_liquidacion, politica_pago, observacion,
        idempotency_key, created_by)
    VALUES (p_id_tienda, v_numero, p_id_proveedor,
        btrim(p_numero_factura), p_fecha_factura, v_moneda, v_tasa,
        p_modo_liquidacion, p_politica_pago, p_observacion, p_idempotency_key, auth.uid())
    RETURNING id INTO v_id;

    FOR v_linea IN SELECT * FROM jsonb_array_elements(p_lineas) LOOP
        v_n := v_n + 1;

        SELECT p.es_combustible INTO v_es_comb
          FROM public.app_dat_producto p
         WHERE p.id = (v_linea->>'id_producto')::bigint AND p.id_tienda = p_id_tienda;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Producto % ajeno a la tienda', v_linea->>'id_producto' USING ERRCODE = '42501'; END IF;

        IF (v_linea->>'cantidad')::numeric <= 0 OR (v_linea->>'costo_unitario')::numeric < 0 THEN
            RAISE EXCEPTION 'Línea inválida: cantidad > 0 y costo >= 0' USING ERRCODE = '22023'; END IF;

        -- D1: el isotanque es texto libre normalizado. Obligatorio si es combustible.
        v_iso := public.fn_combustible_normalizar(v_linea->>'isotanque');
        IF COALESCE(v_es_comb, false) AND v_iso IS NULL THEN
            RAISE EXCEPTION 'ISOTANQUE_REQUERIDO: la línea % (producto %) es combustible y no indica isotanque',
                v_n, v_linea->>'id_producto' USING ERRCODE = '22023';
        END IF;

        INSERT INTO public.fdi_dat_compra_linea (id_compra, id_tienda, id_producto, id_variante,
            id_presentacion, cantidad, costo_unitario, id_almacen, id_ubicacion, isotanque)
        VALUES (v_id, p_id_tienda, (v_linea->>'id_producto')::bigint, (v_linea->>'id_variante')::bigint,
            (v_linea->>'id_presentacion')::bigint, (v_linea->>'cantidad')::numeric,
            (v_linea->>'costo_unitario')::numeric, (v_linea->>'id_almacen')::bigint,
            (v_linea->>'id_ubicacion')::bigint, v_iso);
        v_merc := v_merc + round((v_linea->>'cantidad')::numeric * (v_linea->>'costo_unitario')::numeric, 2);
        v_cant := v_cant + (v_linea->>'cantidad')::numeric;
    END LOOP;

    IF p_ajustes IS NOT NULL AND jsonb_typeof(p_ajustes) = 'array' THEN
        FOR v_ajuste IN SELECT * FROM jsonb_array_elements(p_ajustes) LOOP
            v_tipo := NULLIF(v_ajuste->>'id_tipo_costo', '')::bigint;
            IF v_tipo IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM public.app_cont_tipo_costo t
                 WHERE t.id = v_tipo AND (t.id_tienda IS NULL OR t.id_tienda = p_id_tienda)
            ) THEN
                RAISE EXCEPTION 'El tipo de costo % no es global ni de la tienda %', v_tipo, p_id_tienda
                    USING ERRCODE = '22023';
            END IF;

            v_monto := CASE v_ajuste->>'base'
                         WHEN 'porcentaje' THEN round(v_merc * (v_ajuste->>'valor')::numeric / 100, 2)
                         WHEN 'unidad' THEN round((v_ajuste->>'valor')::numeric * v_cant, 2)
                         ELSE round((v_ajuste->>'valor')::numeric, 2) END;
            INSERT INTO public.fdi_dat_compra_ajuste (id_compra, id_tienda, id_tipo_costo, base, valor,
                reparto, monto_capitalizado, afecta_inventario, origen_pago)
            VALUES (v_id, p_id_tienda, v_tipo,
                COALESCE(NULLIF(v_ajuste->>'base',''), 'global'), (v_ajuste->>'valor')::numeric,
                -- Decisión del dueño: los ajustes de costo se reparten por cantidad.
                'cantidad', v_monto,
                COALESCE((v_ajuste->>'afecta_inventario')::boolean, true),
                CASE WHEN p_modo_liquidacion = 'inversores' THEN 'externo' ELSE 'fondo' END);
        END LOOP;
    END IF;

    PERFORM public.fn_fdi_compra_recalcular(v_id);

    INSERT INTO public.fdi_hist_estado_compra (id_compra, id_tienda, estado_anterior, estado_nuevo, origen, motivo, created_by)
    VALUES (v_id, p_id_tienda, NULL, 'creada', 'automatico', 'Alta de compra', auth.uid());

    RETURN (SELECT jsonb_build_object('status','ok','id_compra',c.id,'numero_compra',c.numero_compra,
                'estado',c.estado,'total_mercancia',c.total_mercancia,'total_ajustes',c.total_ajustes,
                'total_financiado',c.total_financiado,'costo_aterrizado',c.costo_aterrizado,'moneda_total',c.moneda_total)
            FROM public.fdi_dat_compra c WHERE c.id = v_id);
END; $function$;

-- ---------------------------------------------------------------------------
-- 2) Editar
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_compra_editar(
    p_id_compra bigint,
    p_numero_factura text,
    p_fecha_factura date,
    p_moneda_total text,
    p_tasa_factura numeric,
    p_lineas jsonb,
    p_ajustes jsonb DEFAULT '[]'::jsonb,
    p_observacion text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_c record; v_moneda text := upper(btrim(coalesce(p_moneda_total, '')));
    v_linea jsonb; v_ajuste jsonb; v_merc numeric := 0; v_cant numeric := 0; v_monto numeric;
    v_tipo bigint;
    v_n integer := 0; v_iso text; v_es_comb boolean;
BEGIN
    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra FOR UPDATE;
    IF v_c.id IS NULL THEN RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002'; END IF;
    IF auth.uid() IS NOT NULL AND NOT COALESCE(public.fn_user_is_gerente_or_superadmin(v_c.id_tienda), false) THEN
        RAISE EXCEPTION 'Solo gerente o superadmin' USING ERRCODE = '42501'; END IF;
    IF v_c.estado <> 'creada' THEN
        RAISE EXCEPTION 'Solo se edita una compra en estado creada (actual: %)', v_c.estado USING ERRCODE = '22023'; END IF;

    IF btrim(coalesce(p_numero_factura, '')) = '' THEN
        RAISE EXCEPTION 'El número de factura es obligatorio' USING ERRCODE = '22023'; END IF;

    v_moneda := upper(btrim(coalesce(p_moneda_total, '')));
    IF v_moneda NOT IN ('USD','CUP','EUR') OR p_tasa_factura IS NULL OR p_tasa_factura <= 0 THEN
        RAISE EXCEPTION 'Moneda o tasa inválidas' USING ERRCODE = '22023'; END IF;
    IF p_lineas IS NULL OR jsonb_array_length(p_lineas) = 0 THEN
        RAISE EXCEPTION 'La compra necesita al menos una línea' USING ERRCODE = '22023'; END IF;

    UPDATE public.fdi_dat_compra SET numero_factura = btrim(p_numero_factura),
        fecha_factura = p_fecha_factura, moneda_total = v_moneda, tasa_factura = p_tasa_factura,
        observacion = p_observacion, updated_at = now() WHERE id = p_id_compra;

    DELETE FROM public.fdi_dat_compra_ajuste WHERE id_compra = p_id_compra;
    DELETE FROM public.fdi_dat_compra_linea WHERE id_compra = p_id_compra;

    FOR v_linea IN SELECT * FROM jsonb_array_elements(p_lineas) LOOP
        v_n := v_n + 1;

        SELECT p.es_combustible INTO v_es_comb
          FROM public.app_dat_producto p
         WHERE p.id = (v_linea->>'id_producto')::bigint AND p.id_tienda = v_c.id_tienda;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Producto % ajeno a la tienda', v_linea->>'id_producto' USING ERRCODE = '42501'; END IF;

        -- D1: mismo contrato que el alta.
        v_iso := public.fn_combustible_normalizar(v_linea->>'isotanque');
        IF COALESCE(v_es_comb, false) AND v_iso IS NULL THEN
            RAISE EXCEPTION 'ISOTANQUE_REQUERIDO: la línea % (producto %) es combustible y no indica isotanque',
                v_n, v_linea->>'id_producto' USING ERRCODE = '22023';
        END IF;

        INSERT INTO public.fdi_dat_compra_linea (id_compra, id_tienda, id_producto, id_variante,
            id_presentacion, cantidad, costo_unitario, id_almacen, id_ubicacion, isotanque)
        VALUES (p_id_compra, v_c.id_tienda, (v_linea->>'id_producto')::bigint,
            (v_linea->>'id_variante')::bigint, (v_linea->>'id_presentacion')::bigint,
            (v_linea->>'cantidad')::numeric, (v_linea->>'costo_unitario')::numeric,
            (v_linea->>'id_almacen')::bigint, (v_linea->>'id_ubicacion')::bigint, v_iso);
        v_merc := v_merc + round((v_linea->>'cantidad')::numeric * (v_linea->>'costo_unitario')::numeric, 2);
        v_cant := v_cant + (v_linea->>'cantidad')::numeric;
    END LOOP;

    IF p_ajustes IS NOT NULL AND jsonb_typeof(p_ajustes) = 'array' THEN
        FOR v_ajuste IN SELECT * FROM jsonb_array_elements(p_ajustes) LOOP
            v_tipo := NULLIF(v_ajuste->>'id_tipo_costo', '')::bigint;
            IF v_tipo IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM public.app_cont_tipo_costo t
                 WHERE t.id = v_tipo AND (t.id_tienda IS NULL OR t.id_tienda = v_c.id_tienda)
            ) THEN
                RAISE EXCEPTION 'El tipo de costo % no es global ni de la tienda %', v_tipo, v_c.id_tienda
                    USING ERRCODE = '22023';
            END IF;

            v_monto := CASE v_ajuste->>'base'
                         WHEN 'porcentaje' THEN round(v_merc * (v_ajuste->>'valor')::numeric / 100, 2)
                         WHEN 'unidad' THEN round((v_ajuste->>'valor')::numeric * v_cant, 2)
                         ELSE round((v_ajuste->>'valor')::numeric, 2) END;
            INSERT INTO public.fdi_dat_compra_ajuste (id_compra, id_tienda, id_tipo_costo, base, valor,
                reparto, monto_capitalizado, afecta_inventario, origen_pago)
            VALUES (p_id_compra, v_c.id_tienda, v_tipo,
                COALESCE(NULLIF(v_ajuste->>'base',''), 'global'), (v_ajuste->>'valor')::numeric,
                'cantidad', v_monto,
                COALESCE((v_ajuste->>'afecta_inventario')::boolean, true),
                CASE WHEN v_c.modo_liquidacion = 'inversores' THEN 'externo' ELSE 'fondo' END);
        END LOOP;
    END IF;

    PERFORM public.fn_fdi_compra_recalcular(p_id_compra);

    RETURN (SELECT jsonb_build_object('status','ok','id_compra',c.id,'total_mercancia',c.total_mercancia,
                'total_financiado',c.total_financiado,'costo_aterrizado',c.costo_aterrizado)
            FROM public.fdi_dat_compra c WHERE c.id = p_id_compra);
END; $function$;

-- ---------------------------------------------------------------------------
-- 3) Detalle: `isotanque` en cada línea. Conserva `valor_recibido` (13e).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_compra_detalle(p_id_compra bigint)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_c record;
BEGIN
    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra;
    IF v_c.id IS NULL THEN RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002'; END IF;
    IF auth.uid() IS NOT NULL AND NOT COALESCE(public.fn_user_can_access_tienda(v_c.id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la compra %', p_id_compra USING ERRCODE = '42501'; END IF;

    RETURN jsonb_build_object(
        'compra', to_jsonb(v_c),
        'proveedor', (SELECT jsonb_build_object('id',p.id,'denominacion',p.denominacion)
                      FROM public.app_dat_proveedor p WHERE p.id = v_c.id_proveedor),
        'lineas', COALESCE((SELECT jsonb_agg(jsonb_build_object(
                        'id',l.id,'id_producto',l.id_producto,'id_variante',l.id_variante,
                        'id_presentacion',l.id_presentacion,'cantidad',l.cantidad,
                        'costo_unitario',l.costo_unitario,'costo_linea',l.costo_linea,
                        'id_almacen',l.id_almacen,'id_ubicacion',l.id_ubicacion,
                        'isotanque',l.isotanque,
                        'producto',(SELECT pr.denominacion FROM public.app_dat_producto pr WHERE pr.id = l.id_producto)
                    ) ORDER BY l.id) FROM public.fdi_dat_compra_linea l WHERE l.id_compra = p_id_compra), '[]'::jsonb),
        'ajustes', COALESCE((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.id)
                    FROM public.fdi_dat_compra_ajuste a WHERE a.id_compra = p_id_compra), '[]'::jsonb),
        'historial', COALESCE((SELECT jsonb_agg(to_jsonb(h) ORDER BY h.created_at)
                    FROM public.fdi_hist_estado_compra h WHERE h.id_compra = p_id_compra), '[]'::jsonb),
        'recepciones', COALESCE((SELECT jsonb_agg(to_jsonb(r) || jsonb_build_object('valor_recibido', COALESCE(NULLIF(r.monto_valorizado, 0), (SELECT sum(rl.cantidad_recibida * COALESCE(rl.costo_unitario_aplicado, 0)) FROM public.fdi_dat_compra_recepcion_linea rl WHERE rl.id_compra_recepcion = r.id), 0)) ORDER BY r.id)
                    FROM public.fdi_dat_compra_recepcion r WHERE r.id_compra = p_id_compra), '[]'::jsonb));
END; $function$;

-- ---------------------------------------------------------------------------
-- 4) Pendiente de recepción: `isotanque` por línea
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_compra_recepcion_pendiente(p_id_compra bigint)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE v_c record; v jsonb;
BEGIN
    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra;
    IF v_c.id IS NULL THEN RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002'; END IF;
    IF auth.uid() IS NOT NULL AND NOT COALESCE(public.fn_user_can_access_tienda(v_c.id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la compra %', p_id_compra USING ERRCODE = '42501'; END IF;

    SELECT COALESCE(jsonb_agg(jsonb_build_object(
                'id_linea', x.id, 'id_producto', x.id_producto, 'producto', x.producto,
                'cantidad', x.cantidad, 'costo_unitario', x.costo_unitario,
                'isotanque', x.isotanque,
                'recibido', x.recibido, 'pendiente', round(x.cantidad - x.recibido, 4)
            ) ORDER BY x.id), '[]'::jsonb)
      INTO v
    FROM (SELECT l.id, l.id_producto, pr.denominacion AS producto, l.cantidad, l.costo_unitario,
                 l.isotanque,
                 COALESCE((SELECT sum(rl.cantidad_recibida) FROM public.fdi_dat_compra_recepcion_linea rl
                           WHERE rl.id_compra_linea = l.id), 0) AS recibido
          FROM public.fdi_dat_compra_linea l
          JOIN public.app_dat_producto pr ON pr.id = l.id_producto
          WHERE l.id_compra = p_id_compra) x;

    RETURN jsonb_build_object('id_compra', p_id_compra, 'estado', v_c.estado, 'lineas', v);
END; $function$;

-- ---------------------------------------------------------------------------
-- 5) Vincular recepción: escribe el movimiento del tanque
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_fdi_compra_vincular_recepcion(
    p_id_operacion bigint,
    p_id_compra bigint,
    p_lineas jsonb,
    p_confirmar_exceso boolean DEFAULT false,
    p_pct_importadora numeric DEFAULT 0,
    p_base_importadora numeric DEFAULT 0,
    p_reembolso_importadora numeric DEFAULT 0,
    p_origen_pago text DEFAULT 'wallet_importadora'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_c record; v_op_tienda bigint; v_linea jsonb; v_l record;
    v_pend numeric; v_recibido numeric; v_link bigint; v_pend_total numeric := 0;
    v_nuevo text; v_pct numeric := COALESCE(p_pct_importadora, 0);
    v_base numeric := COALESCE(p_base_importadora, 0);
    v_reemb numeric := COALESCE(p_reembolso_importadora, 0);
    v_bruto numeric; v_monto numeric; v_lineas_ok integer := 0;
    v_es_comb boolean; v_iso text; v_mov_comb integer := 0; v_sin_iso integer := 0;
BEGIN
    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra FOR UPDATE;
    IF v_c.id IS NULL THEN RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002'; END IF;
    IF auth.uid() IS NOT NULL AND NOT COALESCE(public.fn_user_is_gerente_or_superadmin(v_c.id_tienda), false) THEN
        RAISE EXCEPTION 'Solo gerente o superadmin' USING ERRCODE = '42501'; END IF;
    IF v_c.estado NOT IN ('reservada','pagada','entrega_parcial') THEN
        RAISE EXCEPTION 'No se recibe una compra en estado %', v_c.estado USING ERRCODE = '22023'; END IF;

    SELECT id_tienda INTO v_op_tienda FROM public.app_dat_operaciones WHERE id = p_id_operacion;
    IF v_op_tienda IS NULL OR v_op_tienda <> v_c.id_tienda THEN
        RAISE EXCEPTION 'La recepción % no pertenece a la tienda de la compra', p_id_operacion USING ERRCODE = 'P0002'; END IF;
    IF EXISTS (SELECT 1 FROM public.fdi_dat_compra_recepcion WHERE id_operacion = p_id_operacion) THEN
        RAISE EXCEPTION 'La recepción % ya está vinculada a una compra', p_id_operacion USING ERRCODE = '22023'; END IF;
    IF p_lineas IS NULL OR jsonb_typeof(p_lineas) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lineas) = 0 THEN
        RAISE EXCEPTION 'Indique las líneas recibidas' USING ERRCODE = '22023'; END IF;
    IF v_pct < 0 OR v_pct > 100 THEN
        RAISE EXCEPTION 'El porcentaje de importadora debe estar en [0, 100]' USING ERRCODE = '22023'; END IF;
    IF v_reemb < 0 THEN RAISE EXCEPTION 'El reembolso no puede ser negativo' USING ERRCODE = '22023'; END IF;
    IF p_origen_pago NOT IN ('wallet_importadora','wallet_proveedor','externo') THEN
        -- Decisión del dueño: el cargo de la recepción no se declara «fondo».
        -- El fondo ya pagó `total_financiado`; si debe pagar este cargo, va como
        -- ajuste posterior financiable desde el detalle de la compra.
        RAISE EXCEPTION 'Origen de pago «fondo» no se admite en la recepción: use wallet_importadora o externo, o declare el cargo como ajuste de la compra'
            USING ERRCODE = '22023';
    END IF;

    -- Base: si no viene, es el valor realmente recibido de la factura.
    IF v_base <= 0 THEN
        FOR v_linea IN SELECT * FROM jsonb_array_elements(p_lineas) LOOP
            SELECT l.id, l.costo_unitario INTO v_l
              FROM public.fdi_dat_compra_linea l
             WHERE l.id = (v_linea->>'id_compra_linea')::bigint AND l.id_compra = p_id_compra;
            IF v_l.id IS NULL THEN
                RAISE EXCEPTION 'La línea % no pertenece a la compra', v_linea->>'id_compra_linea' USING ERRCODE = '22023';
            END IF;
            v_base := v_base + round((v_linea->>'cantidad_recibida')::numeric * COALESCE(v_l.costo_unitario, 0), 2);
        END LOOP;
    END IF;

    v_bruto := round(v_base * v_pct / 100, 2);
    IF v_reemb > v_bruto THEN
        RAISE EXCEPTION 'El reembolso (%) supera el cargo bruto de importadora (%)', v_reemb, v_bruto
            USING ERRCODE = '22023';
    END IF;
    v_monto := v_bruto - v_reemb;

    INSERT INTO public.fdi_dat_compra_recepcion (id_compra, id_tienda, id_operacion, monto_valorizado,
        moneda, tasa_a_base, pct_importadora, base_importadora, monto_importadora,
        reembolso_importadora, origen_pago, created_by)
    VALUES (p_id_compra, v_c.id_tienda, p_id_operacion, v_base, v_c.moneda_total, 1,
        v_pct, v_base, v_monto, v_reemb, p_origen_pago, auth.uid())
    RETURNING id INTO v_link;

    FOR v_linea IN SELECT * FROM jsonb_array_elements(p_lineas) LOOP
        SELECT l.id, l.id_producto, l.cantidad, l.isotanque INTO v_l
        FROM public.fdi_dat_compra_linea l
        WHERE l.id = (v_linea->>'id_compra_linea')::bigint AND l.id_compra = p_id_compra;
        IF v_l.id IS NULL THEN
            RAISE EXCEPTION 'La línea % no pertenece a la compra', v_linea->>'id_compra_linea' USING ERRCODE = '22023'; END IF;

        v_recibido := (v_linea->>'cantidad_recibida')::numeric;
        IF v_recibido IS NULL OR v_recibido <= 0 THEN
            RAISE EXCEPTION 'Cantidad recibida inválida en la línea %', v_l.id USING ERRCODE = '22023'; END IF;

        SELECT COALESCE(sum(rl.cantidad_recibida), 0) INTO v_pend
        FROM public.fdi_dat_compra_recepcion_linea rl WHERE rl.id_compra_linea = v_l.id;
        v_pend := v_l.cantidad - v_pend;

        IF v_recibido > v_pend AND NOT p_confirmar_exceso THEN
            RAISE EXCEPTION 'La línea % tiene pendiente % y se intentan recibir %. Confirma el exceso si es intencionado.',
                v_l.id, v_pend, v_recibido USING ERRCODE = '22023'; END IF;

        INSERT INTO public.fdi_dat_compra_recepcion_linea (id_compra_recepcion, id_tienda,
            id_compra_linea, cantidad_recibida, costo_unitario_aplicado)
        VALUES (v_link, v_c.id_tienda, v_l.id, v_recibido,
            (SELECT costo_unitario FROM public.fdi_dat_compra_linea WHERE id = v_l.id));
        v_lineas_ok := v_lineas_ok + 1;

        -- Sub-libro de combustible: la mercancía entra al tanque de su línea.
        -- Idempotente por (id_operacion, id_compra_linea): reintentar el vínculo
        -- no duplica, y un índice único parcial lo garantiza a nivel de tabla.
        SELECT COALESCE(pr.es_combustible, false)
          INTO v_es_comb
          FROM public.app_dat_producto pr
         WHERE pr.id = v_l.id_producto;

        IF COALESCE(v_es_comb, false) THEN
            v_iso := public.fn_combustible_normalizar(v_l.isotanque);
            IF v_iso IS NULL THEN
                -- Compra histórica sin isotanque: no se bloquea la recepción
                -- (fase 4 lo muestra como warning), pero tampoco se inventa.
                v_sin_iso := v_sin_iso + 1;
            ELSE
                INSERT INTO public.fdi_dat_combustible_movimiento (
                    id_tienda, id_producto, isotanque, tipo, cantidad,
                    id_operacion, id_compra_linea, nota, created_by)
                SELECT v_c.id_tienda, v_l.id_producto, v_iso, 'recepcion', v_recibido,
                       p_id_operacion, v_l.id, NULL, auth.uid()
                 WHERE NOT EXISTS (
                    SELECT 1 FROM public.fdi_dat_combustible_movimiento m
                     WHERE m.tipo = 'recepcion'
                       AND m.id_operacion = p_id_operacion
                       AND m.id_compra_linea = v_l.id);
                IF FOUND THEN
                    v_mov_comb := v_mov_comb + 1;
                END IF;
            END IF;
        END IF;
    END LOOP;

    -- Atribución explícita: cada línea del vínculo apunta a su línea real de
    -- recepción. Sin esto el reparto de la segunda recepción no sabe de quién
    -- es cada costo.
    UPDATE public.fdi_dat_compra_recepcion_linea crl
       SET id_recepcion_producto = (
            SELECT rp.id
              FROM public.app_dat_recepcion_productos rp
              JOIN public.fdi_dat_compra_linea cl ON cl.id = crl.id_compra_linea
             WHERE rp.id_operacion = p_id_operacion
               AND rp.id_producto = cl.id_producto
               AND rp.id_variante IS NOT DISTINCT FROM cl.id_variante
             ORDER BY rp.id
             LIMIT 1)
     WHERE crl.id_compra_recepcion = v_link;

    -- El valor recibido queda escrito en el vínculo (el detalle lo mostraba 0).
    UPDATE public.fdi_dat_compra_recepcion
       SET monto_valorizado = v_base
     WHERE id = v_link;

    SELECT COALESCE(sum(GREATEST(l.cantidad - COALESCE((
                SELECT sum(rl.cantidad_recibida) FROM public.fdi_dat_compra_recepcion_linea rl
                WHERE rl.id_compra_linea = l.id), 0), 0)), 0)
      INTO v_pend_total
    FROM public.fdi_dat_compra_linea l WHERE l.id_compra = p_id_compra;

    v_nuevo := CASE WHEN v_pend_total <= 0 THEN 'completada' ELSE 'entrega_parcial' END;

    UPDATE public.fdi_dat_compra SET estado = v_nuevo, updated_at = now() WHERE id = p_id_compra;

    INSERT INTO public.fdi_hist_estado_compra (id_compra, id_tienda, estado_anterior, estado_nuevo,
        origen, motivo, created_by)
    VALUES (p_id_compra, v_c.id_tienda, v_c.estado, v_nuevo, 'automatico',
        'Recepción ' || p_id_operacion, auth.uid());

    RETURN jsonb_build_object('status','ok','id_compra',p_id_compra,'id_operacion',p_id_operacion,
        'estado',v_nuevo,'pendiente_total',v_pend_total,'id_compra_recepcion',v_link,
        'base_importadora',v_base,'monto_bruto_importadora',v_bruto,
        'reembolso_importadora',v_reemb,'cargo_importadora',v_monto,
        'lineas',v_lineas_ok,
        'combustible_movimientos',v_mov_comb,
        'combustible_sin_isotanque',v_sin_iso);
END; $function$;

REVOKE ALL ON FUNCTION public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_fdi_compra_detalle(bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_fdi_compra_recepcion_pendiente(bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_detalle(bigint) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_recepcion_pendiente(bigint) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6) Verificación interna: firmas intactas y contrato de combustible presente
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    d text;
BEGIN
    IF to_regprocedure('public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid)') IS NULL THEN
        RAISE EXCEPTION 'Cambió la firma de fn_fdi_compra_crear';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text)') IS NULL THEN
        RAISE EXCEPTION 'Cambió la firma de fn_fdi_compra_editar';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text)') IS NULL THEN
        RAISE EXCEPTION 'Cambió la firma de fn_fdi_compra_vincular_recepcion';
    END IF;

    d := pg_get_functiondef('public.fn_fdi_compra_crear(bigint,bigint,text,date,text,numeric,jsonb,jsonb,text,text,text,uuid)'::regprocedure);
    IF position('ISOTANQUE_REQUERIDO' in d) = 0 OR position('isotanque' in d) = 0 THEN
        RAISE EXCEPTION 'fn_fdi_compra_crear no aplica el contrato de isotanque';
    END IF;

    d := pg_get_functiondef('public.fn_fdi_compra_editar(bigint,text,date,text,numeric,jsonb,jsonb,text)'::regprocedure);
    IF position('ISOTANQUE_REQUERIDO' in d) = 0 OR position('isotanque' in d) = 0 THEN
        RAISE EXCEPTION 'fn_fdi_compra_editar no aplica el contrato de isotanque';
    END IF;

    d := pg_get_functiondef('public.fn_fdi_compra_detalle(bigint)'::regprocedure);
    IF position('isotanque' in d) = 0 THEN
        RAISE EXCEPTION 'fn_fdi_compra_detalle no devuelve isotanque';
    END IF;

    d := pg_get_functiondef('public.fn_fdi_compra_recepcion_pendiente(bigint)'::regprocedure);
    IF position('isotanque' in d) = 0 THEN
        RAISE EXCEPTION 'fn_fdi_compra_recepcion_pendiente no devuelve isotanque';
    END IF;

    d := pg_get_functiondef('public.fn_fdi_compra_vincular_recepcion(bigint,bigint,jsonb,boolean,numeric,numeric,numeric,text)'::regprocedure);
    IF position('fdi_dat_combustible_movimiento' in d) = 0 THEN
        RAISE EXCEPTION 'fn_fdi_compra_vincular_recepcion no escribe el sub-libro de combustible';
    END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;