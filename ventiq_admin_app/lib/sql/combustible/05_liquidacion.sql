-- ============================================================================
-- 05_liquidacion.sql — Combustibles (fase 7): liquidación por isotanque
--
-- Plan: docs/planes/combustibles/PLAN.md · Fase 7 · D2/D5/D6/D7.
-- REQUIERE: 01_esquema.sql + 02_funciones.sql aplicados y el motor FDI vivo
--           (`_fdi_ops_elegibles`, `fdi_dat_liquidacion*`, `_fdi_aplicar_movimiento`,
--           `fn_user_is_dueno`, `trg_fdi_repartir_ganancia`).
--
-- Contenido:
--   1. `fdi_dat_liquidacion_combustible` (satélite: qué tanque/producto se liquidó)
--   2. `_fdi_combustible_ventas_elegibles(...)`  · base compartida STABLE
--   3. `fn_fdi_liquidacion_combustible_preview(...)`        · STABLE, sin escrituras
--   4. `fn_fdi_crear_liquidacion_combustible(...)`          · una transacción
--   5. Permisos y verificación interna
--
-- ----------------------------------------------------------------------------
-- DECISIONES QUE IMPLEMENTA
--
-- · D5 — RPC nueva; `fn_fdi_crear_liquidacion` NO se toca (sigue con 11
--   parámetros para el pase newa → main). Todo el cálculo de venta/costo sale
--   de la misma cascada y de la misma tabla de pagos que la global.
--
-- · D6 — El no-solape NO se reimplementa: esta RPC inserta sus órdenes en
--   `fdi_dat_liquidacion_orden` (id_operacion_venta UNIQUE) y la global las
--   ignora sola porque `_fdi_ops_elegibles` excluye lo ya presente.
--
-- · D7 — Si hay ganancia retirada (`monto_ganancia_retirada > 0` en cualquier
--   línea del detalle) se exige ser dueño ANTES de escribir nada: el trigger
--   `trg_fdi_repartir_ganancia` exige dueño y porcentajes que sumen 100 por
--   cada fila de detalle, y estallar a mitad de la liquidación es peor que un
--   error claro `SOLO_DUENO`. Sin retirada, basta gerente/superadmin.
--
-- ----------------------------------------------------------------------------
-- REGLAS DE CÁLCULO (idénticas a la global, ver `fondo_inversion_schema.sql`)
--
--   Elegibles = `_fdi_ops_elegibles(tienda, desde, hasta, modo)`
--               ∩ órdenes que `fn_combustible_asignacion_fifo` asigna al
--                 isotanque (ventana hasta `p_hasta`, sin `p_desde`: el FIFO
--                 acumula desde el origen y el periodo lo decide la elegibilidad,
--                 que es la que conoce el modo).
--
--   venta_total = Σ `COALESCE(pv.monto_cup_equivalente, pv.monto)` de los pagos
--                 de esas órdenes (equivalente CUP, la misma regla que la global).
--
--   costo_total = Σ cantidad extraída × costo histórico, **solo de las líneas
--                 de ese producto**, con la cascada `app_dat_precio_costo`
--                 (vigente al `created_at` de la operación) → `precio_promedio`
--                 de la presentación → `precio_promedio` de la presentación base
--                 → 0, multiplicada por la tasa de la tienda
--                 (`tasa_cambio_extraoficial.activo` vigente a la fecha).
--
--   ganancia    = venta_total − costo_total.
--
-- DESVIACIÓN DELIBERADA frente a la global (una línea, documentada): la global
-- hace `CROSS JOIN LATERAL` de la tasa, así que si la tienda NO tiene tasa
-- `tasa_cambio_extraoficial` vigente el costo entero se va a 0 (el COALESCE con
-- el fallback queda muerto). Aquí se usa `LEFT JOIN LATERAL` + el fallback
-- `tasas_conversion` (USD→CUP) + 1, que es lo que el propio COALESCE de la
-- global pretende. Con una tienda con tasa —el caso real— los números son
-- idénticos; sin tasa, aquí el costo es el correcto en vez de 0.
--
-- ALCANCE DE UNA ORDEN: el pago es por orden, así que la orden se atribuye
-- ENTERA al tanque (venta completa y costo completo de sus líneas del producto).
-- Por eso se rechaza `VENTA_MIXTA`. Corolario conocido y aceptado: si el FIFO
-- parte una misma orden entre dos tanques, la orden se liquida UNA sola vez (la
-- del primer tanque que la liquide); el segundo tanque ya no la ve. Nunca se
-- cuenta dos veces.
--
-- Aditiva e idempotente. No modifica filas históricas de ventas, pagos, costos
-- ni liquidaciones previas. ROLLBACK: 05_liquidacion_rollback.sql
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 0) Preflight: sin dependencias no se intenta nada
-- ---------------------------------------------------------------------------
DO $$
BEGIN
    IF to_regclass('public.fdi_dat_combustible_venta') IS NULL
       OR to_regclass('public.fdi_dat_combustible_movimiento') IS NULL THEN
        RAISE EXCEPTION 'Falta el sub-libro de combustible (aplique 01_esquema.sql)';
    END IF;
    IF to_regprocedure('public.fn_combustible_normalizar(text)') IS NULL
       OR to_regprocedure('public.fn_combustible_asignacion_fifo(bigint,bigint,date,date)') IS NULL THEN
        RAISE EXCEPTION 'Faltan funciones de combustible (aplique 02_funciones.sql)';
    END IF;
    IF to_regclass('public.fdi_dat_liquidacion') IS NULL
       OR to_regclass('public.fdi_dat_liquidacion_detalle') IS NULL
       OR to_regclass('public.fdi_dat_liquidacion_orden') IS NULL THEN
        RAISE EXCEPTION 'Falta el motor FDI de liquidaciones (aplique fondo_inversion_schema.sql)';
    END IF;
    IF to_regprocedure('public._fdi_ops_elegibles(bigint,date,date,text)') IS NULL THEN
        RAISE EXCEPTION 'Falta _fdi_ops_elegibles(bigint,date,date,text)';
    END IF;
    IF to_regprocedure('public._fdi_aplicar_movimiento(bigint,bigint,smallint,text,numeric,character varying,bigint,bigint,bigint,text,uuid,bigint,numeric)') IS NULL THEN
        RAISE EXCEPTION 'Falta _fdi_aplicar_movimiento con la firma esperada';
    END IF;
    IF to_regprocedure('public.fn_user_is_dueno(bigint)') IS NULL THEN
        RAISE EXCEPTION 'Falta fn_user_is_dueno: no se puede exigir SOLO_DUENO';
    END IF;
    -- El no-solape depende de este UNIQUE: si falta, esto no funciona.
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint c
         WHERE c.conrelid = 'public.fdi_dat_liquidacion_orden'::regclass
           AND c.contype = 'u'
           AND c.conkey @> ARRAY[(SELECT attnum FROM pg_attribute
                                   WHERE attrelid = 'public.fdi_dat_liquidacion_orden'::regclass
                                     AND attname = 'id_operacion_venta')]::smallint[]
    ) THEN
        RAISE EXCEPTION 'Falta el UNIQUE de fdi_dat_liquidacion_orden.id_operacion_venta (garantía del no-solape)';
    END IF;
    -- La liquidación por tanque congela sobre esta clave.
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint c
         WHERE c.conrelid = 'public.fdi_dat_combustible_venta'::regclass
           AND c.contype = 'u'
           AND c.conkey @> ARRAY[(SELECT attnum FROM pg_attribute
                                   WHERE attrelid = 'public.fdi_dat_combustible_venta'::regclass
                                     AND attname = 'id_operacion_venta')]::smallint[]
    ) THEN
        RAISE EXCEPTION 'Falta el UNIQUE (id_operacion_venta, id_producto, isotanque) de fdi_dat_combustible_venta';
    END IF;
END;
$$;

-- ===========================================================================
-- 1) SATÉLITE: qué tanque/producto liquidó cada liquidación
--    `fdi_dat_liquidacion` NO se amplía (alcance en observacion + aquí).
-- ===========================================================================
CREATE TABLE IF NOT EXISTS public.fdi_dat_liquidacion_combustible (
    id_liquidacion bigint PRIMARY KEY
                   REFERENCES public.fdi_dat_liquidacion(id) ON DELETE CASCADE,
    id_tienda      bigint NOT NULL REFERENCES public.app_dat_tienda(id),
    id_producto    bigint NOT NULL REFERENCES public.app_dat_producto(id),
    isotanque      text   NOT NULL CHECK (btrim(isotanque) <> ''),
    created_at     timestamptz NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.fdi_dat_liquidacion_combustible
    IS 'Alcance de una liquidación por isotanque: una fila por liquidación (PK), con tienda, producto e isotanque normalizado. La liquidación en sí vive en fdi_dat_liquidacion; el no-solape, en fdi_dat_liquidacion_orden.';
COMMENT ON COLUMN public.fdi_dat_liquidacion_combustible.isotanque
    IS 'Isotanque normalizado (fn_combustible_normalizar). Nunca «SIN ASIGNAR»: ese comodín no se liquida.';

CREATE INDEX IF NOT EXISTS idx_fdi_liquidacion_combustible_alcance
    ON public.fdi_dat_liquidacion_combustible (id_tienda, id_producto, isotanque, created_at DESC);

-- RLS + policy de lectura. La escritura es SOLO por la RPC (SECURITY DEFINER):
-- no se abre INSERT/UPDATE/DELETE al cliente, a diferencia de las tablas del
-- sub-libro (01_esquema.sql), porque aquí no hay ninguna escritura de cliente.
ALTER TABLE public.fdi_dat_liquidacion_combustible ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS fdi_liquidacion_combustible_select ON public.fdi_dat_liquidacion_combustible;
CREATE POLICY fdi_liquidacion_combustible_select ON public.fdi_dat_liquidacion_combustible
    FOR SELECT TO authenticated
    USING (public.fn_user_can_read_tienda(id_tienda));

REVOKE ALL ON public.fdi_dat_liquidacion_combustible FROM PUBLIC, anon;
GRANT SELECT ON public.fdi_dat_liquidacion_combustible TO authenticated, service_role;

-- ===========================================================================
-- 2) BASE COMPARTIDA — una sola definición de venta/costo por orden
--    La usan preview y la RPC: así el wizard no puede mentir.
-- ===========================================================================
CREATE OR REPLACE FUNCTION public._fdi_combustible_ventas_elegibles(
    p_id_tienda   bigint,
    p_id_producto bigint,
    p_isotanque   text,
    p_desde       date,
    p_hasta       date,
    p_modo        text DEFAULT 'creacion'
)
RETURNS TABLE (
    id_operacion_venta bigint,
    fecha              timestamptz,
    cantidad_asignada  numeric,
    venta_cup          numeric,
    costo_cup          numeric,
    es_mixta           boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
    WITH fallback AS (
        -- Siempre 1 fila (si no hay tasa USD→CUP, NULL) para no perder el costo.
        SELECT (SELECT tc.tasa
                  FROM public.tasas_conversion tc
                 WHERE tc.moneda_origen = 'USD'
                   AND tc.moneda_destino = 'CUP'
                 ORDER BY tc.fecha_actualizacion DESC
                 LIMIT 1) AS tasa
    ),
    fifo AS (
        -- Ventana hasta `p_hasta` y SIN `p_desde`: el FIFO acumula desde el
        -- origen (así la asignación es la correcta) y el periodo lo decide
        -- `_fdi_ops_elegibles`, que conoce el modo de filtro.
        SELECT f.id_operacion_venta,
               sum(f.cantidad) AS cantidad_asignada
          FROM public.fn_combustible_asignacion_fifo(p_id_tienda, p_id_producto, NULL, p_hasta) f
         WHERE f.isotanque = public.fn_combustible_normalizar(p_isotanque)
         GROUP BY f.id_operacion_venta
    ),
    cand AS (
        SELECT e.id AS id_operacion_venta,
               e.ts_op AS fecha,
               fi.cantidad_asignada
          FROM public._fdi_ops_elegibles(p_id_tienda, p_desde, p_hasta, p_modo) e
          JOIN fifo fi ON fi.id_operacion_venta = e.id
    ),
    pagos AS (
        -- Mismo equivalente CUP que fn_fdi_crear_liquidacion.
        SELECT c.id_operacion_venta,
               COALESCE(sum(COALESCE(pv.monto_cup_equivalente, pv.monto)), 0) AS venta_cup
          FROM cand c
          LEFT JOIN public.app_dat_pago_venta pv ON pv.id_operacion_venta = c.id_operacion_venta
         GROUP BY c.id_operacion_venta
    ),
    lineas AS (
        -- SOLO las líneas de este producto: es un tanque, no la tienda.
        SELECT c.id_operacion_venta,
               c.fecha,
               ep.cantidad,
               ep.id_presentacion,
               ep.id_producto
          FROM cand c
          JOIN public.app_dat_extraccion_productos ep
            ON ep.id_operacion = c.id_operacion_venta
           AND ep.id_producto = p_id_producto
         WHERE ep.cantidad > 0
    ),
    costo AS (
        SELECT l.id_operacion_venta,
               COALESCE(sum(
                   l.cantidad
                   * COALESCE(cos.costo_usd, 0)
                   * COALESCE(t.tasa, fb.tasa, 1)), 0) AS costo_cup
          FROM lineas l
          CROSS JOIN LATERAL (
                SELECT COALESCE(
                    (SELECT pc.precio_costo_usd
                       FROM public.app_dat_precio_costo pc
                      WHERE pc.id_presentacion = l.id_presentacion
                        AND pc.created_at <= l.fecha
                      ORDER BY pc.created_at DESC
                      LIMIT 1),
                    (SELECT pp.precio_promedio
                       FROM public.app_dat_producto_presentacion pp
                      WHERE pp.id = l.id_presentacion),
                    (SELECT pb.precio_promedio
                       FROM public.app_dat_producto_presentacion pb
                      WHERE pb.id_producto = l.id_producto
                        AND pb.es_base = true
                      ORDER BY pb.id
                      LIMIT 1),
                    0) AS costo_usd
          ) cos
          -- LEFT: sin tasa de tienda se usa el fallback, no se pierde la fila.
          LEFT JOIN LATERAL (
                SELECT tc.valor_cambio AS tasa
                  FROM public.tasa_cambio_extraoficial tc
                 WHERE tc.id_tienda = p_id_tienda
                   AND tc.activo = true
                   AND tc.created_at::date <= l.fecha::date
                 ORDER BY tc.created_at DESC
                 LIMIT 1
          ) t ON true
          CROSS JOIN fallback fb
         GROUP BY l.id_operacion_venta
    ),
    mixtas AS (
        -- El pago es por orden: si la orden lleva otro producto, no se puede
        -- atribuir entera a este tanque.
        SELECT DISTINCT c.id_operacion_venta
          FROM cand c
          JOIN public.app_dat_extraccion_productos ep2
            ON ep2.id_operacion = c.id_operacion_venta
         WHERE ep2.id_producto <> p_id_producto
    )
    SELECT c.id_operacion_venta,
           c.fecha,
           c.cantidad_asignada,
           COALESCE(pg.venta_cup, 0),
           COALESCE(co.costo_cup, 0),
           (mx.id_operacion_venta IS NOT NULL)
      FROM cand c
      LEFT JOIN pagos pg ON pg.id_operacion_venta = c.id_operacion_venta
      LEFT JOIN costo co ON co.id_operacion_venta = c.id_operacion_venta
      LEFT JOIN mixtas mx ON mx.id_operacion_venta = c.id_operacion_venta
     ORDER BY c.fecha, c.id_operacion_venta;
$function$;

COMMENT ON FUNCTION public._fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text)
    IS 'Base de la liquidación por isotanque: por cada orden elegible asignada al isotanque devuelve venta CUP, costo CUP (solo líneas de ese producto) y si es venta mixta. STABLE, solo lectura. La comparten el preview y la RPC.';

-- ===========================================================================
-- 3) PREVIEW — mismas cifras que escribiría la RPC, sin escribir nada
-- ===========================================================================
CREATE OR REPLACE FUNCTION public.fn_fdi_liquidacion_combustible_preview(
    p_id_tienda   bigint,
    p_id_producto bigint,
    p_isotanque   text,
    p_desde       date,
    p_hasta       date,
    p_modo        text DEFAULT 'creacion'
) RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_iso          text := public.fn_combustible_normalizar(p_isotanque);
    v_modo         text := lower(coalesce(nullif(trim(p_modo), ''), 'creacion'));
    v_prod         record;
    v_ordenes      jsonb;
    v_venta        numeric := 0;
    v_costo        numeric := 0;
    v_cant         integer := 0;
    v_mixtas       jsonb := '[]'::jsonb;
    v_ya           jsonb := '[]'::jsonb;
    v_sin_asignar  numeric := 0;
    v_puede        boolean := false;
    v_motivo       text;
BEGIN
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_can_read_tienda(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Sin acceso a la tienda %', p_id_tienda USING ERRCODE = '42501';
    END IF;

    IF p_desde IS NULL OR p_hasta IS NULL OR p_hasta < p_desde THEN
        RAISE EXCEPTION 'PERIODO_INVALIDO: el periodo debe tener desde y hasta, con hasta >= desde'
            USING ERRCODE = '22023';
    END IF;

    IF v_iso IS NULL THEN
        RAISE EXCEPTION 'ISOTANQUE_REQUERIDO: indique el isotanque a liquidar'
            USING ERRCODE = '22023';
    END IF;

    IF v_iso = 'SIN ASIGNAR' THEN
        RAISE EXCEPTION 'ISOTANQUE_INVALIDO: «SIN ASIGNAR» es el comodín de lectura del FIFO, no un isotanque real'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.id, p.denominacion, p.sku, p.um, COALESCE(p.es_combustible, false) AS es_combustible
      INTO v_prod
      FROM public.app_dat_producto p
     WHERE p.id = p_id_producto
       AND p.id_tienda = p_id_tienda
       AND p.deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ENCONTRADO: el producto % no existe en la tienda % o está eliminado',
            p_id_producto, p_id_tienda USING ERRCODE = 'P0002';
    END IF;

    IF NOT v_prod.es_combustible THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ES_COMBUSTIBLE: el producto % (%) no está marcado como combustible',
            p_id_producto, v_prod.denominacion USING ERRCODE = '22023';
    END IF;

    SELECT COALESCE(jsonb_agg(jsonb_build_object(
                       'id_operacion_venta', h.id_operacion_venta,
                       'fecha',              h.fecha,
                       'cantidad_asignada',  h.cantidad_asignada,
                       'venta_cup',          round(h.venta_cup, 2),
                       'costo_cup',          round(h.costo_cup, 2),
                       'ganancia_cup',       round(h.venta_cup - h.costo_cup, 2),
                       'es_mixta',           h.es_mixta)
                   ORDER BY h.fecha, h.id_operacion_venta), '[]'::jsonb),
           COALESCE(sum(h.venta_cup), 0),
           COALESCE(sum(h.costo_cup), 0),
           count(*)::integer
      INTO v_ordenes, v_venta, v_costo, v_cant
      FROM public._fdi_combustible_ventas_elegibles(
               p_id_tienda, p_id_producto, v_iso, p_desde, p_hasta, v_modo) h;

    SELECT COALESCE(jsonb_agg((o->>'id_operacion_venta')::bigint
                              ORDER BY (o->>'id_operacion_venta')::bigint), '[]'::jsonb)
      INTO v_mixtas
      FROM jsonb_array_elements(v_ordenes) o
     WHERE (o->>'es_mixta')::boolean;

    -- Informativo: ventas de este tanque en el periodo que ya están liquidadas
    -- (global o por otro tanque). No se re-liquidan: eso ya lo garantiza
    -- `_fdi_ops_elegibles`.
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
                       'id_operacion_venta', x.id_op,
                       'id_liquidacion',     x.id_liq)
                   ORDER BY x.id_op), '[]'::jsonb)
      INTO v_ya
      FROM (
            SELECT DISTINCT f.id_operacion_venta AS id_op,
                            lo.id_liquidacion     AS id_liq
              FROM public.fn_combustible_asignacion_fifo(p_id_tienda, p_id_producto, p_desde, p_hasta) f
              JOIN public.fdi_dat_liquidacion_orden lo
                ON lo.id_operacion_venta = f.id_operacion_venta
             WHERE f.isotanque = v_iso
      ) x;

    -- Vendido del producto que el FIFO no pudo colocar en ningún tanque: si es
    -- > 0 el wizard debe avisar de que esa venta no entra en ningún tanque.
    SELECT COALESCE(sum(f.cantidad), 0)
      INTO v_sin_asignar
      FROM public.fn_combustible_asignacion_fifo(p_id_tienda, p_id_producto, p_desde, p_hasta) f
     WHERE f.isotanque = 'SIN ASIGNAR';

    v_puede := (v_cant > 0 AND jsonb_array_length(v_mixtas) = 0);

    IF v_cant = 0 THEN
        v_motivo := CASE WHEN jsonb_array_length(v_ya) > 0 THEN 'YA_LIQUIDADAS'
                         ELSE 'NO_HAY_ORDENES' END;
    ELSIF jsonb_array_length(v_mixtas) > 0 THEN
        v_motivo := 'VENTA_MIXTA';
    ELSE
        v_motivo := NULL;
    END IF;

    RETURN jsonb_build_object(
        'id_tienda',             p_id_tienda,
        'id_producto',           p_id_producto,
        'producto',              v_prod.denominacion,
        'sku',                   v_prod.sku,
        'um',                    v_prod.um,
        'isotanque',             v_iso,
        'desde',                 p_desde,
        'hasta',                 p_hasta,
        'modo',                  v_modo,
        'cantidad_ordenes',      v_cant,
        'ordenes',               v_ordenes,
        'venta_total',           round(v_venta, 2),
        'costo_total',           round(v_costo, 2),
        'ganancia',              round(v_venta - v_costo, 2),
        'ordenes_ya_liquidadas', v_ya,
        'ventas_mixtas',         v_mixtas,
        'sin_asignar',           v_sin_asignar,
        'puede_liquidar',        v_puede,
        'motivo_no_liquidable',  v_motivo);
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)
    IS 'Preview de la liquidación por isotanque: mismas órdenes y cifras que escribiría fn_fdi_crear_liquidacion_combustible, más ordenes_ya_liquidadas y ventas_mixtas (informativos) y sin_asignar del producto. STABLE: no escribe.';

-- ===========================================================================
-- 4) RPC — liquidación por isotanque (una sola transacción)
-- ===========================================================================
CREATE OR REPLACE FUNCTION public.fn_fdi_crear_liquidacion_combustible(
    p_id_tienda         bigint,
    p_id_producto       bigint,
    p_isotanque         text,
    p_desde             date,
    p_hasta             date,
    p_modo              text    DEFAULT 'creacion',
    p_id_cuenta_destino bigint  DEFAULT NULL,
    p_detalle           jsonb   DEFAULT '[]'::jsonb,
    p_observacion       text    DEFAULT NULL,
    p_idempotency_key   uuid    DEFAULT NULL,
    p_repartir_igual    boolean DEFAULT false
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
    v_uid             uuid := auth.uid();
    v_iso             text := public.fn_combustible_normalizar(p_isotanque);
    v_modo            text := lower(coalesce(nullif(trim(p_modo), ''), 'creacion'));
    v_prod            record;
    v_existente       bigint;
    v_cuenta_tienda   bigint;
    v_id_liquidacion  bigint;
    v_venta_total     numeric;
    v_costo_total     numeric;
    v_ganancia        numeric;
    v_cant_ordenes    integer;
    v_mixtas          integer;
    v_ya_global       integer := 0;
    v_retirada_total  numeric := 0;
    v_equiv_retirada  numeric := 0;
    v_diferencia      numeric := 0;
    v_det             jsonb;
    v_id_medio        smallint;
    v_moneda          text;
    v_retirada        numeric;
    v_vendido         numeric;
    v_inversion       numeric;
    v_id_detalle      bigint;
    v_observacion     text;
    v_congeladas      integer;
BEGIN
    -- ---------------------------------------------------------------- permisos
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Se requiere un usuario autenticado' USING ERRCODE = '42501';
    END IF;

    IF NOT COALESCE(public.fn_user_is_gerente_or_superadmin(p_id_tienda), false) THEN
        RAISE EXCEPTION 'Solo gerente o superadmin puede liquidar' USING ERRCODE = '42501';
    END IF;

    -- ------------------------------------------------------------ validaciones
    IF p_desde IS NULL OR p_hasta IS NULL OR p_hasta < p_desde THEN
        RAISE EXCEPTION 'PERIODO_INVALIDO: el periodo debe tener desde y hasta, con hasta >= desde'
            USING ERRCODE = '22023';
    END IF;

    IF v_modo NOT IN ('creacion', 'completado', 'turnos_abiertos') THEN
        RAISE EXCEPTION 'MODO_INVALIDO: el modo debe ser creacion, completado o turnos_abiertos (recibido: %)', p_modo
            USING ERRCODE = '22023';
    END IF;

    IF v_iso IS NULL THEN
        RAISE EXCEPTION 'ISOTANQUE_REQUERIDO: indique el isotanque a liquidar'
            USING ERRCODE = '22023';
    END IF;

    IF v_iso = 'SIN ASIGNAR' THEN
        RAISE EXCEPTION 'ISOTANQUE_INVALIDO: «SIN ASIGNAR» es el comodín de lectura del FIFO, no un isotanque real'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.id, p.denominacion, p.sku, p.um, COALESCE(p.es_combustible, false) AS es_combustible
      INTO v_prod
      FROM public.app_dat_producto p
     WHERE p.id = p_id_producto
       AND p.id_tienda = p_id_tienda
       AND p.deleted_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ENCONTRADO: el producto % no existe en la tienda % o está eliminado',
            p_id_producto, p_id_tienda USING ERRCODE = 'P0002';
    END IF;

    IF NOT v_prod.es_combustible THEN
        RAISE EXCEPTION 'PRODUCTO_NO_ES_COMBUSTIBLE: el producto % (%) no está marcado como combustible',
            p_id_producto, v_prod.denominacion USING ERRCODE = '22023';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'IDEMPOTENCY_KEY_REQUERIDA: la clave de idempotencia es obligatoria'
            USING ERRCODE = '22023';
    END IF;

    -- ------------------------------------------------------------ idempotencia
    PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key::text, 0));
    -- Serializa por tanque: dos liquidaciones concurrentes del mismo tanque no
    -- pueden repartirse las mismas órdenes (el UNIQUE de liquidacion_orden
    -- también lo impediría, pero así el error es legible).
    PERFORM pg_advisory_xact_lock(
        hashtextextended('fdi_liq_combustible:' || p_id_tienda || ':' || p_id_producto || ':' || v_iso, 0));

    SELECT id INTO v_existente
      FROM public.fdi_dat_liquidacion
     WHERE idempotency_key = p_idempotency_key;

    IF v_existente IS NOT NULL THEN
        -- Misma clave ⇒ misma liquidación. Si la clave se reusó con otro
        -- alcance, se rechaza en vez de mentir.
        IF NOT EXISTS (
            SELECT 1 FROM public.fdi_dat_liquidacion_combustible lc
             WHERE lc.id_liquidacion = v_existente
               AND lc.id_tienda = p_id_tienda
               AND lc.id_producto = p_id_producto
               AND lc.isotanque = v_iso
        ) THEN
            RAISE EXCEPTION 'IDEMPOTENCY_KEY_REUSED: la clave % ya se usó con otra liquidación', p_idempotency_key
                USING ERRCODE = '22023';
        END IF;

        RETURN jsonb_build_object(
            'status',          'ok',
            'duplicada',       true,
            'id_liquidacion',  v_existente,
            'id_tienda',       p_id_tienda,
            'id_producto',     p_id_producto,
            'isotanque',       v_iso,
            'mensaje',         'Liquidación ya registrada con esa clave: no se duplicó nada');
    END IF;

    IF p_id_cuenta_destino IS NULL THEN
        RAISE EXCEPTION 'CUENTA_DESTINO_REQUERIDA: indique la cuenta destino de la liquidación'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT c.id_tienda INTO v_cuenta_tienda
      FROM public.fdi_dat_cuenta c
     WHERE c.id = p_id_cuenta_destino AND c.activo;

    IF v_cuenta_tienda IS NULL OR v_cuenta_tienda <> p_id_tienda THEN
        RAISE EXCEPTION 'La cuenta destino % no existe o no es de la tienda %',
            p_id_cuenta_destino, p_id_tienda USING ERRCODE = 'P0002';
    END IF;

    -- -------------------------------------------------- órdenes elegibles del tanque
    CREATE TEMP TABLE _fdi_comb_pagos ON COMMIT DROP AS
    SELECT 1::smallint AS id_medio_pago, 'CUP'::text AS moneda,
           0::numeric AS monto_vendido, 0::numeric AS monto_cup
    WHERE false;

    CREATE TEMP TABLE _fdi_comb_elig ON COMMIT DROP AS
    SELECT * FROM public._fdi_combustible_ventas_elegibles(
                      p_id_tienda, p_id_producto, v_iso, p_desde, p_hasta, v_modo);

    SELECT count(*),
           count(*) FILTER (WHERE e.es_mixta),
           COALESCE(sum(e.venta_cup), 0),
           COALESCE(sum(e.costo_cup), 0)
      INTO v_cant_ordenes, v_mixtas, v_venta_total, v_costo_total
      FROM _fdi_comb_elig e;

    v_mixtas := COALESCE(v_mixtas, 0);

    IF v_cant_ordenes = 0 THEN
        -- ¿Se explica por una liquidación previa (global o de otro tanque)?
        SELECT count(*)
          INTO v_ya_global
          FROM (
                SELECT DISTINCT f.id_operacion_venta
                  FROM public.fn_combustible_asignacion_fifo(p_id_tienda, p_id_producto, p_desde, p_hasta) f
                  JOIN public.fdi_dat_liquidacion_orden lo
                    ON lo.id_operacion_venta = f.id_operacion_venta
                 WHERE f.isotanque = v_iso
          ) y;

        IF v_ya_global > 0 THEN
            RAISE EXCEPTION 'NO_HAY_ORDENES: el isotanque % no tiene ventas pendientes de liquidar en el periodo; % venta(s) de ese tanque ya se liquidaron (global o por isotanque)',
                v_iso, v_ya_global USING ERRCODE = 'P0002';
        END IF;

        RAISE EXCEPTION 'NO_HAY_ORDENES: el isotanque % no tiene ventas de % asignadas sin liquidar en el periodo',
            v_iso, v_prod.denominacion USING ERRCODE = 'P0002';
    END IF;

    IF v_mixtas > 0 THEN
        RAISE EXCEPTION 'VENTA_MIXTA: % orden(es) del isotanque % llevan otros productos; el pago es por orden y no se puede atribuir entero al tanque',
            v_mixtas, v_iso
            USING ERRCODE = 'P0001',
                  DETAIL = (SELECT string_agg(e.id_operacion_venta::text, ',' ORDER BY e.id_operacion_venta)
                              FROM _fdi_comb_elig e WHERE e.es_mixta);
    END IF;

    v_ganancia := v_venta_total - v_costo_total;

    -- ------------------------------------------------ pagos por medio/moneda
    DELETE FROM _fdi_comb_pagos;
    INSERT INTO _fdi_comb_pagos (id_medio_pago, moneda, monto_vendido, monto_cup)
    SELECT pv.id_medio_pago,
           COALESCE(NULLIF(TRIM(pv.moneda), ''), 'CUP') AS moneda,
           SUM(pv.monto) AS monto_vendido,
           SUM(COALESCE(pv.monto_cup_equivalente, pv.monto)) AS monto_cup
      FROM _fdi_comb_elig e
      JOIN public.app_dat_pago_venta pv ON pv.id_operacion_venta = e.id_operacion_venta
     GROUP BY pv.id_medio_pago, COALESCE(NULLIF(TRIM(pv.moneda), ''), 'CUP');

    -- Validar el detalle enviado (mismas reglas que la global) y sumar la
    -- retirada antes de escribir: el dueño se exige ANTES, no a mitad.
    FOR v_det IN SELECT * FROM jsonb_array_elements(COALESCE(p_detalle, '[]'::jsonb))
    LOOP
        v_id_medio := (v_det->>'id_medio_pago')::smallint;
        v_moneda   := COALESCE(NULLIF(TRIM(v_det->>'moneda'), ''), 'CUP');
        v_retirada := COALESCE((v_det->>'monto_ganancia_retirada')::numeric, 0);

        SELECT p.monto_vendido INTO v_vendido
          FROM _fdi_comb_pagos p
         WHERE p.id_medio_pago = v_id_medio AND p.moneda = v_moneda;

        IF v_vendido IS NULL THEN
            RAISE EXCEPTION 'Detalle con medio/moneda sin ventas en el tanque: % %',
                v_id_medio, v_moneda USING ERRCODE = 'P0002';
        END IF;
        IF v_retirada < 0 OR v_retirada > v_vendido THEN
            RAISE EXCEPTION 'Ganancia a retirar (%) fuera de rango para % %',
                v_retirada, v_id_medio, v_moneda USING ERRCODE = 'P0002';
        END IF;

        v_retirada_total := v_retirada_total + v_retirada;
    END LOOP;

    -- D7: con retirada, el trigger de reparto exige dueño y 100 % por fila.
    IF v_retirada_total > 0 AND NOT COALESCE(public.fn_user_is_dueno(p_id_tienda), false) THEN
        RAISE EXCEPTION 'SOLO_DUENO: solo el dueño puede retirar ganancia de una liquidación (retirada %)',
            v_retirada_total USING ERRCODE = '42501';
    END IF;

    -- ------------------------------------------------------- fila de liquidación
    v_observacion := COALESCE(NULLIF(btrim(COALESCE(p_observacion, '')), '') || ' · ', '')
                     || 'Liquidación por isotanque ' || v_iso
                     || ' · ' || v_prod.denominacion
                     || ' · ' || p_desde::text || ' a ' || p_hasta::text;

    INSERT INTO public.fdi_dat_liquidacion (
        id_tienda, idempotency_key, fecha_desde, fecha_hasta, modo_filtro,
        venta_total, costo_total, ganancia_reporte,
        tasa_validacion, ganancia_retirada_equivalente, diferencia_ganancia,
        confirmada_con_diferencia, repartir_igual, id_cuenta_destino,
        cantidad_ordenes, observacion, created_by
    ) VALUES (
        p_id_tienda, p_idempotency_key, p_desde, p_hasta, v_modo,
        v_venta_total, v_costo_total, v_ganancia,
        NULL, 0, 0,
        false, p_repartir_igual, p_id_cuenta_destino,
        v_cant_ordenes, v_observacion, v_uid
    ) RETURNING id INTO v_id_liquidacion;

    -- ------------------------------------ detalle por medio/moneda + movimientos
    v_equiv_retirada := 0;
    FOR v_id_medio, v_moneda, v_vendido IN
        SELECT p.id_medio_pago, p.moneda, p.monto_vendido FROM _fdi_comb_pagos p
    LOOP
        SELECT
            COALESCE((d->>'monto_ganancia_retirada')::numeric, 0),
            CASE
              WHEN d ? 'monto_inversion' THEN (d->>'monto_inversion')::numeric
              WHEN d ? 'depositar_inversion' AND NOT (d->>'depositar_inversion')::boolean
                THEN 0
              ELSE NULL
            END
        INTO v_retirada, v_inversion
        FROM jsonb_array_elements(COALESCE(p_detalle, '[]'::jsonb)) d
        WHERE (d->>'id_medio_pago')::smallint = v_id_medio
          AND COALESCE(NULLIF(TRIM(d->>'moneda'), ''), 'CUP') = v_moneda
        LIMIT 1;

        v_retirada := COALESCE(v_retirada, 0);
        -- Sin monto_inversion explícito: depósito = vendido − ganancia (legado).
        IF v_inversion IS NULL THEN
            v_inversion := v_vendido - v_retirada;
        END IF;
        IF v_inversion < 0 OR v_inversion > v_vendido - v_retirada + 0.01 THEN
            RAISE EXCEPTION 'Inversión a depositar (%) fuera de rango para % %',
                v_inversion, v_id_medio, v_moneda USING ERRCODE = 'P0002';
        END IF;

        INSERT INTO public.fdi_dat_liquidacion_detalle (
            id_liquidacion, id_medio_pago, moneda,
            monto_vendido, monto_ganancia_retirada, monto_inversion
        ) VALUES (
            v_id_liquidacion, v_id_medio, v_moneda,
            v_vendido, v_retirada, v_inversion
        ) RETURNING id INTO v_id_detalle;

        -- El trigger de inversores puede ajustar centavos de la ganancia; la
        -- inversión pedida se conserva (mismo criterio que la global).
        SELECT COALESCE(sum(monto), 0) INTO v_retirada
          FROM public.fdi_dat_inversor_reparto WHERE id_detalle = v_id_detalle;

        UPDATE public.fdi_dat_liquidacion_detalle
           SET monto_ganancia_retirada = v_retirada
         WHERE id = v_id_detalle;

        -- Sin p_tasa_validacion (la firma de esta RPC no la lleva): solo CUP
        -- suma equivalente, igual que la global.
        IF v_moneda = 'CUP' THEN
            v_equiv_retirada := v_equiv_retirada + v_retirada;
        END IF;

        IF v_inversion > 0 THEN
            PERFORM public._fdi_aplicar_movimiento(
                p_id_tienda, p_id_cuenta_destino, v_id_medio, v_moneda,
                v_inversion, 'liquidacion',
                p_id_liquidacion := v_id_liquidacion,
                p_observacion := 'Liquidación por isotanque ' || v_iso
                                 || ' (' || p_desde || ' a ' || p_hasta || ')');
        END IF;
    END LOOP;

    -- --------------------------------------- órdenes liquidadas (no-solape, D6)
    INSERT INTO public.fdi_dat_liquidacion_orden (id_liquidacion, id_operacion_venta)
    SELECT v_id_liquidacion, e.id_operacion_venta FROM _fdi_comb_elig e;

    -- ------------------------------------------------------------- satélite
    INSERT INTO public.fdi_dat_liquidacion_combustible (
        id_liquidacion, id_tienda, id_producto, isotanque
    ) VALUES (
        v_id_liquidacion, p_id_tienda, p_id_producto, v_iso
    );

    -- -------------------------------------------------- congelar la asignación
    -- Inserta si no existe y actualiza si existía sin liquidación. Nunca pisa
    -- una fila ya congelada (id_liquidacion no nulo).
    INSERT INTO public.fdi_dat_combustible_venta (
        id_tienda, id_producto, isotanque, id_operacion_venta, cantidad, id_liquidacion
    )
    SELECT p_id_tienda, p_id_producto, v_iso, e.id_operacion_venta,
           e.cantidad_asignada, v_id_liquidacion
      FROM _fdi_comb_elig e
    ON CONFLICT (id_operacion_venta, id_producto, isotanque) DO UPDATE
       SET id_liquidacion = EXCLUDED.id_liquidacion,
           cantidad       = EXCLUDED.cantidad
     WHERE public.fdi_dat_combustible_venta.id_liquidacion IS NULL;

    -- El congelado es parte del contrato: si alguna orden no quedó ligada a ESTA
    -- liquidación, no se deja una liquidación a medias.
    SELECT count(*)
      INTO v_congeladas
      FROM _fdi_comb_elig e
      JOIN public.fdi_dat_combustible_venta v
        ON v.id_operacion_venta = e.id_operacion_venta
       AND v.id_producto = p_id_producto
       AND v.isotanque = v_iso
     WHERE v.id_liquidacion = v_id_liquidacion;

    IF v_congeladas <> v_cant_ordenes THEN
        RAISE EXCEPTION 'CONGELADO_INCOMPLETO: se congelaron % de % ventas del isotanque %',
            v_congeladas, v_cant_ordenes, v_iso USING ERRCODE = 'P0001';
    END IF;

    UPDATE public.fdi_dat_liquidacion
       SET ganancia_retirada_equivalente = v_equiv_retirada,
           diferencia_ganancia = v_diferencia
     WHERE id = v_id_liquidacion;

    RETURN jsonb_build_object(
        'status',            'ok',
        'duplicada',         false,
        'id_liquidacion',    v_id_liquidacion,
        'id_tienda',         p_id_tienda,
        'id_producto',       p_id_producto,
        'producto',          v_prod.denominacion,
        'isotanque',         v_iso,
        'desde',             p_desde,
        'hasta',             p_hasta,
        'modo',              v_modo,
        'cantidad_ordenes',  v_cant_ordenes,
        'venta_total',       round(v_venta_total, 2),
        'costo_total',       round(v_costo_total, 2),
        'ganancia_reporte',  round(v_ganancia, 2),
        'ganancia_retirada', round(v_equiv_retirada, 2),
        'diferencia',        v_diferencia,
        'ventas_congeladas', v_congeladas,
        'observacion',       v_observacion);
END;
$function$;

COMMENT ON FUNCTION public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)
    IS 'Liquida fondo/ganancia de las ventas de un isotanque en un periodo: mismas cifras y reparto que la global, inserta las órdenes en fdi_dat_liquidacion_orden (no-solape gratis) y congela fdi_dat_combustible_venta con id_liquidacion. Todo en una transacción. Rechaza VENTA_MIXTA, exige SOLO_DUENO si hay ganancia retirada e idempotencia por clave.';

-- ===========================================================================
-- 5) Permisos
--    El helper NO se expone al cliente: es implementación del preview y de la
--    RPC (que son SECURITY DEFINER y lo llaman como dueño).
-- ===========================================================================
REVOKE ALL ON FUNCTION public._fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._fdi_combustible_ventas_elegibles(bigint,bigint,text,date,date,text)
    TO service_role;

REVOKE ALL ON FUNCTION public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)
    TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)
    TO authenticated, service_role;

-- ===========================================================================
-- 6) Verificación interna
-- ===========================================================================
DO $$
DECLARE
    v integer;
    v_def text;
BEGIN
    IF to_regclass('public.fdi_dat_liquidacion_combustible') IS NULL THEN
        RAISE EXCEPTION 'Falta la tabla satélite fdi_dat_liquidacion_combustible';
    END IF;

    SELECT count(*) INTO v FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'fdi_dat_liquidacion_combustible'
       AND column_name IN ('id_liquidacion','id_tienda','id_producto','isotanque','created_at');
    IF v <> 5 THEN
        RAISE EXCEPTION 'fdi_dat_liquidacion_combustible debe tener 5 columnas (hay %)', v;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                    WHERE n.nspname = 'public' AND c.relname = 'fdi_dat_liquidacion_combustible'
                      AND c.relrowsecurity) THEN
        RAISE EXCEPTION 'RLS debe estar activo en fdi_dat_liquidacion_combustible';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_policies
                    WHERE schemaname = 'public' AND tablename = 'fdi_dat_liquidacion_combustible'
                      AND cmd = 'SELECT' AND qual LIKE '%fn_user_can_read_tienda%') THEN
        RAISE EXCEPTION 'Falta la policy SELECT por fn_user_can_read_tienda';
    END IF;

    -- La FK debe borrar el satélite con la liquidación (y no dejar huérfanos).
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conrelid = 'public.fdi_dat_liquidacion_combustible'::regclass
           AND contype = 'f'
           AND confrelid = 'public.fdi_dat_liquidacion'::regclass
           AND confdeltype = 'c'
    ) THEN
        RAISE EXCEPTION 'La FK id_liquidacion debe ser ON DELETE CASCADE';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                    WHERE n.nspname = 'public'
                      AND p.proname = '_fdi_combustible_ventas_elegibles'
                      AND p.provolatile = 's') THEN
        RAISE EXCEPTION 'El helper _fdi_combustible_ventas_elegibles debe ser STABLE';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                    WHERE n.nspname = 'public'
                      AND p.proname = 'fn_fdi_liquidacion_combustible_preview'
                      AND p.provolatile = 's') THEN
        RAISE EXCEPTION 'El preview debe ser STABLE';
    END IF;

    v_def := pg_get_functiondef('public.fn_fdi_liquidacion_combustible_preview(bigint,bigint,text,date,date,text)'::regprocedure);
    IF position('INSERT INTO' IN v_def) > 0
       OR position('UPDATE public.' IN v_def) > 0
       OR position('DELETE FROM' IN v_def) > 0 THEN
        RAISE EXCEPTION 'El preview no puede escribir';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                    WHERE n.nspname = 'public'
                      AND p.proname = 'fn_fdi_crear_liquidacion_combustible'
                      AND p.prosecdef
                      AND p.proconfig IS NOT NULL
                      AND 'search_path=public' = ANY (p.proconfig)) THEN
        RAISE EXCEPTION 'fn_fdi_crear_liquidacion_combustible debe ser SECURITY DEFINER con search_path = public';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                    WHERE n.nspname = 'public'
                      AND p.proname = 'fn_fdi_crear_liquidacion_combustible'
                      AND COALESCE(array_length(p.proargnames, 1), 0) = 11) THEN
        RAISE EXCEPTION 'fn_fdi_crear_liquidacion_combustible debe tener 11 parámetros';
    END IF;

    -- La global NO se tocó: sigue con 11 parámetros.
    IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                    WHERE n.nspname = 'public'
                      AND p.proname = 'fn_fdi_crear_liquidacion'
                      AND COALESCE(array_length(p.proargnames, 1), 0) = 11) THEN
        RAISE EXCEPTION 'fn_fdi_crear_liquidacion debe seguir con 11 parámetros';
    END IF;

    v_def := pg_get_functiondef('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)'::regprocedure);
    IF position('fdi_dat_liquidacion_orden' IN v_def) = 0 THEN
        RAISE EXCEPTION 'La RPC debe insertar en fdi_dat_liquidacion_orden (no-solape)';
    END IF;
    IF position('fdi_dat_combustible_venta' IN v_def) = 0 THEN
        RAISE EXCEPTION 'La RPC debe congelar fdi_dat_combustible_venta';
    END IF;
    IF position('SOLO_DUENO' IN v_def) = 0
       OR position('fn_user_is_dueno' IN v_def) = 0 THEN
        RAISE EXCEPTION 'La RPC debe exigir dueño cuando hay ganancia retirada (SOLO_DUENO)';
    END IF;
    IF position('VENTA_MIXTA' IN v_def) = 0 THEN
        RAISE EXCEPTION 'La RPC debe rechazar VENTA_MIXTA';
    END IF;
    IF position('NO_HAY_ORDENES' IN v_def) = 0 THEN
        RAISE EXCEPTION 'La RPC debe fallar con NO_HAY_ORDENES';
    END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';

COMMIT;