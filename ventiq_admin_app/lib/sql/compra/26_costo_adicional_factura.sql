-- ============================================================================
-- 26_costo_adicional_factura.sql
--
-- Un costo que se añade desde el detalle de una compra ya pagada entra en la
-- factura: sube total_financiado y se cubre en el mismo acto.
--   · modo inversores: p_aportes (uno o varios inversores; admite 50-50)
--   · modo fondo: p_fuentes, con reserva, movimiento y pago propios
-- El ajuste nace `declarado`, igual que los costos del alta. No queda un
-- concepto aparte «por financiar».
--
-- No repara compras históricas. Eso está en 25_costos_posteriores_a_factura.sql.
-- Aplicar antes de publicar el cliente que llama a esta firma.
-- ROLLBACK: 26_costo_adicional_factura_rollback.sql
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF to_regclass('public.fdi_dat_compra_ajuste') IS NULL THEN
        RAISE EXCEPTION '26: falta fdi_dat_compra_ajuste';
    END IF;
    IF to_regprocedure('public.fn_fdi_compra_recalcular(bigint)') IS NULL THEN
        RAISE EXCEPTION '26: falta fn_fdi_compra_recalcular';
    END IF;
END;
$pre$;

-- El total financiado puede subir fuera de creada; no puede bajar.
CREATE OR REPLACE FUNCTION public.fn_fdi_compra_modo_inmutable()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
    IF NEW.modo_liquidacion IS DISTINCT FROM OLD.modo_liquidacion THEN
        IF OLD.estado <> 'creada' THEN
            RAISE EXCEPTION 'El modo de liquidación de la compra #% no cambia fuera de creada (actual: %)',
                OLD.id, OLD.estado USING ERRCODE = '22023';
        END IF;
        IF EXISTS (SELECT 1 FROM public.fdi_dat_compra_aporte a WHERE a.id_compra = OLD.id)
           OR EXISTS (SELECT 1 FROM public.fdi_dat_compra_reserva r WHERE r.id_compra = OLD.id) THEN
            RAISE EXCEPTION 'La compra #% ya tiene dinero comprometido: no se cambia el modo de liquidación',
                OLD.id USING ERRCODE = '22023';
        END IF;
    END IF;

    IF NEW.total_financiado IS DISTINCT FROM OLD.total_financiado
       AND OLD.estado <> 'creada' THEN
        IF NEW.total_financiado < OLD.total_financiado THEN
            RAISE EXCEPTION 'El total financiado de la compra #% está congelado fuera de creada (actual: %)',
                OLD.id, OLD.estado USING ERRCODE = '22023';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

-- El aporte posterior solo entra cuando el alta del costo de factura lo autoriza.
CREATE OR REPLACE FUNCTION public.fn_fdi_aporte_validar()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
    v_modo      text;
    v_total     numeric;
    v_tienda    bigint;
    v_estado    text;
    v_vigentes  numeric;
    v_faltante  numeric;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Un aporte no se borra: devuélvalo (queda el rastro del dinero)'
            USING ERRCODE = '22023';
    END IF;

    SELECT c.modo_liquidacion, c.total_financiado, c.id_tienda, c.estado
      INTO v_modo, v_total, v_tienda, v_estado
      FROM public.fdi_dat_compra c
     WHERE c.id = NEW.id_compra
       FOR UPDATE OF c;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'La compra % no existe', NEW.id_compra USING ERRCODE = 'P0002';
    END IF;

    IF v_modo <> 'inversores' THEN
        RAISE EXCEPTION 'La compra #% se liquida con el fondo: no admite aportes de inversores',
            NEW.id_compra USING ERRCODE = '22023';
    END IF;

    IF NEW.id_tienda <> v_tienda THEN
        RAISE EXCEPTION 'El aporte es de la tienda % y la compra de la %',
            NEW.id_tienda, v_tienda USING ERRCODE = '42501';
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF NEW.id_compra    <> OLD.id_compra
           OR NEW.id_tienda <> OLD.id_tienda
           OR NEW.id_inversor <> OLD.id_inversor
           OR NEW.naturaleza  <> OLD.naturaleza
           OR NEW.moneda      <> OLD.moneda
           OR NEW.monto       <> OLD.monto
           OR NEW.tasa_a_total <> OLD.tasa_a_total
           OR NEW.tasa_interes IS DISTINCT FROM OLD.tasa_interes
           OR NEW.comprobante IS DISTINCT FROM OLD.comprobante
           OR NEW.created_at  <> OLD.created_at THEN
            RAISE EXCEPTION 'Un aporte registrado es inmutable: sólo cambia su estado a devuelto'
                USING ERRCODE = '22023';
        END IF;
        IF OLD.estado = 'devuelto' AND NEW.estado = 'aportado' THEN
            RAISE EXCEPTION 'Un aporte devuelto no se reactiva: registre uno nuevo'
                USING ERRCODE = '22023';
        END IF;
        RETURN NEW;
    END IF;

    IF v_estado <> 'creada' THEN
        IF COALESCE(current_setting('fdi.costo_factura_posterior', true), '') <> '1'
           OR v_estado NOT IN ('pagada', 'entrega_parcial', 'completada') THEN
            RAISE EXCEPTION 'Sólo se aporta a una compra en estado creada (actual: %)', v_estado
                USING ERRCODE = '22023';
        END IF;
    END IF;

    IF NEW.tasa_interes IS NOT NULL AND NEW.naturaleza <> 'pasivo' THEN
        RAISE EXCEPTION 'Sólo un aporte con naturaleza pasivo devenga interés (recibido: %)',
            NEW.naturaleza USING ERRCODE = '22023';
    END IF;

    IF NEW.estado = 'aportado' THEN
        SELECT COALESCE(sum(a.monto_eq_total), 0) INTO v_vigentes
          FROM public.fdi_dat_compra_aporte a
         WHERE a.id_compra = NEW.id_compra
           AND a.estado = 'aportado';

        v_faltante := v_total - v_vigentes;
        IF NEW.monto_eq_total > v_faltante THEN
            RAISE EXCEPTION 'El aporte de % excede el faltante de la compra #% (faltan %)',
                NEW.monto_eq_total, NEW.id_compra, round(v_faltante, 2)
                USING ERRCODE = '22023';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP FUNCTION IF EXISTS public.fn_fdi_compra_ajuste_agregar(bigint, bigint, text, numeric, text, boolean, uuid);
DROP FUNCTION IF EXISTS public.fn_fdi_compra_ajuste_agregar(bigint, bigint, text, numeric, text, boolean, uuid, bigint);

CREATE OR REPLACE FUNCTION public.fn_fdi_compra_ajuste_agregar(
    p_id_compra         bigint,
    p_id_tipo_costo     bigint,
    p_base              text    DEFAULT 'global',
    p_valor             numeric DEFAULT NULL,
    p_reparto           text    DEFAULT 'valor',
    p_afecta_inventario boolean DEFAULT true,
    p_idempotency_key   uuid    DEFAULT NULL,
    p_aportes           jsonb   DEFAULT NULL,
    p_fuentes           jsonb   DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_c          record;
    v_id         bigint;
    v_existe     bigint;
    v_cant       numeric;
    v_monto      numeric;
    v_aporte     jsonb;
    v_fuente     jsonb;
    v_inv        record;
    v_suma       numeric := 0;
    v_id_aporte  bigint;
    v_saldo      numeric;
    v_cubierto   numeric := 0;
    v_res_id     bigint;
    v_mov        bigint;
    v_link       record;
    v_qty_total  numeric;
    v_qty_link   numeric;
    v_share      numeric;
    v_bases      integer;
    v_base_tot   numeric;
    v_r          record;
    v_base       bigint;
    v_delta      numeric;
    v_nombres    text := '';
BEGIN
    IF p_idempotency_key IS NOT NULL THEN
        SELECT id INTO v_existe FROM public.fdi_dat_compra_ajuste
         WHERE idempotency_key = p_idempotency_key;
        IF FOUND THEN
            RETURN jsonb_build_object('status', 'ok', 'id_ajuste', v_existe, 'duplicada', true);
        END IF;
    END IF;

    SELECT * INTO v_c FROM public.fdi_dat_compra WHERE id = p_id_compra FOR UPDATE;
    IF v_c.id IS NULL THEN
        RAISE EXCEPTION 'Compra % no encontrada', p_id_compra USING ERRCODE = 'P0002';
    END IF;
    IF auth.uid() IS NOT NULL
       AND NOT COALESCE(public.fn_user_is_gerente_or_superadmin(v_c.id_tienda), false) THEN
        RAISE EXCEPTION 'Solo gerente o superadmin' USING ERRCODE = '42501';
    END IF;
    IF v_c.estado NOT IN ('pagada', 'entrega_parcial', 'completada') THEN
        RAISE EXCEPTION 'El costo adicional de la factura requiere una compra pagada (actual: %)', v_c.estado
            USING ERRCODE = '22023';
    END IF;
    IF p_base NOT IN ('global', 'porcentaje', 'unidad') THEN
        RAISE EXCEPTION 'Base de ajuste inválida: %', p_base USING ERRCODE = '22023';
    END IF;
    IF p_reparto NOT IN ('valor', 'peso', 'cantidad') THEN
        RAISE EXCEPTION 'Reparto inválido: %', p_reparto USING ERRCODE = '22023';
    END IF;
    IF p_valor IS NULL OR p_valor <= 0 THEN
        RAISE EXCEPTION 'El valor del ajuste debe ser > 0' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.app_cont_tipo_costo WHERE id = p_id_tipo_costo) THEN
        RAISE EXCEPTION 'El tipo de costo % no existe', p_id_tipo_costo USING ERRCODE = 'P0002';
    END IF;

    SELECT COALESCE(sum(cantidad), 0) INTO v_cant
      FROM public.fdi_dat_compra_linea WHERE id_compra = p_id_compra;

    v_monto := CASE p_base
                 WHEN 'porcentaje' THEN round(v_c.total_mercancia * p_valor / 100, 2)
                 WHEN 'unidad'     THEN round(p_valor * v_cant, 2)
                 ELSE round(p_valor, 2)
               END;
    IF v_monto <= 0 THEN
        RAISE EXCEPTION 'El costo adicional debe ser mayor que 0' USING ERRCODE = '22023';
    END IF;

    IF v_c.modo_liquidacion = 'inversores' THEN
        IF p_aportes IS NULL OR jsonb_typeof(p_aportes) <> 'array'
           OR jsonb_array_length(p_aportes) = 0 THEN
            RAISE EXCEPTION 'Indique quién pagó este costo de la factura'
                USING ERRCODE = '22023';
        END IF;
        FOR v_aporte IN SELECT * FROM jsonb_array_elements(p_aportes) LOOP
            IF NULLIF(v_aporte->>'id_inversor', '') IS NULL
               OR NULLIF(v_aporte->>'monto', '') IS NULL THEN
                RAISE EXCEPTION 'Cada aporte necesita id_inversor y monto'
                    USING ERRCODE = '22023';
            END IF;
            IF (v_aporte->>'monto')::numeric <= 0
               OR (v_aporte->>'monto')::numeric <> round((v_aporte->>'monto')::numeric, 2) THEN
                RAISE EXCEPTION 'El monto de cada aporte debe ser mayor que 0 y con dos decimales'
                    USING ERRCODE = '22023';
            END IF;
            SELECT * INTO v_inv
              FROM public.fdi_dat_inversor i
             WHERE i.id = (v_aporte->>'id_inversor')::bigint
               AND i.id_tienda = v_c.id_tienda;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'El inversor % no es de la tienda %',
                    v_aporte->>'id_inversor', v_c.id_tienda USING ERRCODE = '22023';
            END IF;
            IF COALESCE(v_inv.activo, true) = false THEN
                RAISE EXCEPTION 'El inversor % está inactivo', v_inv.nombre USING ERRCODE = '22023';
            END IF;
            v_suma := v_suma + (v_aporte->>'monto')::numeric;
            v_nombres := v_nombres || CASE WHEN v_nombres = '' THEN '' ELSE ', ' END
                || v_inv.nombre || ' ' || to_char((v_aporte->>'monto')::numeric, 'FM999999990.00');
        END LOOP;
        IF v_suma <> v_monto THEN
            RAISE EXCEPTION 'Los aportes del costo deben cubrir % y suman %', v_monto, v_suma
                USING ERRCODE = '22023';
        END IF;
    ELSE
        IF p_fuentes IS NULL OR jsonb_typeof(p_fuentes) <> 'array'
           OR jsonb_array_length(p_fuentes) = 0 THEN
            RAISE EXCEPTION 'Indique la fuente del fondo que paga este costo'
                USING ERRCODE = '22023';
        END IF;
        FOR v_fuente IN SELECT * FROM jsonb_array_elements(p_fuentes) LOOP
            IF NULLIF(v_fuente->>'id_cuenta', '') IS NULL
               OR NULLIF(v_fuente->>'id_medio_pago', '') IS NULL
               OR NULLIF(btrim(v_fuente->>'moneda'), '') IS NULL
               OR NULLIF(v_fuente->>'monto', '') IS NULL
               OR NULLIF(v_fuente->>'tasa', '') IS NULL THEN
                RAISE EXCEPTION 'Cada fuente necesita id_cuenta, id_medio_pago, moneda, monto y tasa'
                    USING ERRCODE = '22023';
            END IF;
            IF (v_fuente->>'monto')::numeric <= 0
               OR (v_fuente->>'monto')::numeric <> round((v_fuente->>'monto')::numeric, 2)
               OR (v_fuente->>'tasa')::numeric <= 0 THEN
                RAISE EXCEPTION 'Monto (dos decimales) y tasa positivos en cada fuente'
                    USING ERRCODE = '22023';
            END IF;
            IF v_fuente->>'moneda' IS DISTINCT FROM v_c.moneda_total
               OR (v_fuente->>'tasa')::numeric <> 1 THEN
                RAISE EXCEPTION 'La fuente del costo debe estar en la moneda de la compra (%)',
                    v_c.moneda_total USING ERRCODE = '22023';
            END IF;
            v_cubierto := v_cubierto
                + round((v_fuente->>'monto')::numeric * (v_fuente->>'tasa')::numeric, 2);
        END LOOP;
        IF v_cubierto <> v_monto THEN
            RAISE EXCEPTION 'Las fuentes cubren % y el costo necesita %', v_cubierto, v_monto
                USING ERRCODE = '22023';
        END IF;
    END IF;

    INSERT INTO public.fdi_dat_compra_ajuste (
        id_compra, id_tienda, id_tipo_costo, base, valor, reparto,
        monto_capitalizado, afecta_inventario, origen_pago, estado, idempotency_key
    ) VALUES (
        p_id_compra, v_c.id_tienda, p_id_tipo_costo, p_base, p_valor, 'cantidad',
        v_monto, COALESCE(p_afecta_inventario, true), 'fondo', 'declarado',
        p_idempotency_key
    ) RETURNING id INTO v_id;

    PERFORM public.fn_fdi_compra_recalcular(p_id_compra);

    UPDATE public.fdi_dat_compra
       SET total_financiado = total_financiado + v_monto,
           updated_at = now()
     WHERE id = p_id_compra;

    IF v_c.modo_liquidacion = 'inversores' THEN
        PERFORM set_config('fdi.costo_factura_posterior', '1', true);
        FOR v_aporte IN SELECT * FROM jsonb_array_elements(p_aportes) LOOP
            INSERT INTO public.fdi_dat_compra_aporte (
                id_compra, id_tienda, id_inversor, naturaleza, moneda, monto,
                tasa_a_total, observacion, estado, created_by
            ) VALUES (
                p_id_compra, v_c.id_tienda, (v_aporte->>'id_inversor')::bigint,
                'anticipo', v_c.moneda_total, (v_aporte->>'monto')::numeric,
                1, format('Costo adicional de factura #%s', v_id),
                'aportado', auth.uid()
            ) RETURNING id INTO v_id_aporte;

            INSERT INTO public.fdi_dat_compra_pago (
                id_compra, id_tienda, id_cuenta, id_medio_pago, moneda,
                monto, tasa_a_total, monto_eq_total, origen, id_aporte,
                id_movimiento, id_ajuste, created_by
            ) VALUES (
                p_id_compra, v_c.id_tienda, NULL, NULL, v_c.moneda_total,
                (v_aporte->>'monto')::numeric, 1, (v_aporte->>'monto')::numeric,
                'aporte', v_id_aporte, NULL, v_id, auth.uid()
            );
        END LOOP;
        PERFORM set_config('fdi.costo_factura_posterior', '0', true);

        SELECT COALESCE(sum(a.monto_eq_total), 0) INTO v_suma
          FROM public.fdi_dat_compra_aporte a
         WHERE a.id_compra = p_id_compra AND a.estado = 'aportado';
        IF v_suma <> (SELECT total_financiado FROM public.fdi_dat_compra WHERE id = p_id_compra) THEN
            RAISE EXCEPTION 'Los aportes no cubren el total de la factura'
                USING ERRCODE = '22023';
        END IF;
    ELSE
        FOR v_fuente IN SELECT * FROM jsonb_array_elements(p_fuentes) LOOP
            SELECT s.saldo INTO v_saldo
              FROM public.fdi_dat_saldo s
              JOIN public.fdi_dat_cuenta c ON c.id = s.id_cuenta
              JOIN public.fdi_dat_concepto co ON co.id = c.id_concepto
              JOIN public.app_nom_medio_pago mp ON mp.id = s.id_medio_pago
             WHERE s.id_tienda = v_c.id_tienda AND c.id_tienda = v_c.id_tienda
               AND co.id_tienda = v_c.id_tienda AND c.activo AND co.activo AND mp.es_activo
               AND s.id_cuenta = (v_fuente->>'id_cuenta')::bigint
               AND s.id_medio_pago = (v_fuente->>'id_medio_pago')::smallint
               AND s.moneda = v_fuente->>'moneda'
             FOR UPDATE OF s;
            IF NOT FOUND OR v_saldo < (v_fuente->>'monto')::numeric THEN
                RAISE EXCEPTION 'Saldo insuficiente o fuente inactiva para el costo %', v_id
                    USING ERRCODE = 'P0002';
            END IF;

            INSERT INTO public.fdi_dat_compra_reserva (
                id_compra, id_tienda, id_cuenta, id_medio_pago, moneda, monto,
                tasa_a_total, monto_eq_total, estado, id_ajuste, idempotency_key, created_by
            ) VALUES (
                v_c.id, v_c.id_tienda,
                (v_fuente->>'id_cuenta')::bigint, (v_fuente->>'id_medio_pago')::smallint,
                v_fuente->>'moneda', (v_fuente->>'monto')::numeric,
                (v_fuente->>'tasa')::numeric,
                round((v_fuente->>'monto')::numeric * (v_fuente->>'tasa')::numeric, 2),
                'activa', v_id, p_idempotency_key, auth.uid()
            ) RETURNING id INTO v_res_id;

            v_mov := public._fdi_aplicar_movimiento(
                v_c.id_tienda,
                (v_fuente->>'id_cuenta')::bigint,
                (v_fuente->>'id_medio_pago')::smallint,
                v_fuente->>'moneda',
                -(v_fuente->>'monto')::numeric,
                'pago_compra',
                p_observacion := format('Costo adicional #%s de la compra #%s', v_id, v_c.numero_compra),
                p_id_compra   := v_c.id,
                p_tasa        := (v_fuente->>'tasa')::numeric);

            UPDATE public.fdi_dat_compra_reserva
               SET estado = 'consumida', id_movimiento = v_mov, updated_at = now()
             WHERE id = v_res_id;

            INSERT INTO public.fdi_dat_compra_pago (
                id_compra, id_tienda, id_cuenta, id_medio_pago, moneda,
                monto, tasa_a_total, monto_eq_total, origen, id_movimiento,
                id_ajuste, idempotency_key, created_by
            ) VALUES (
                v_c.id, v_c.id_tienda,
                (v_fuente->>'id_cuenta')::bigint, (v_fuente->>'id_medio_pago')::smallint,
                v_fuente->>'moneda',
                (v_fuente->>'monto')::numeric, (v_fuente->>'tasa')::numeric,
                round((v_fuente->>'monto')::numeric * (v_fuente->>'tasa')::numeric, 2),
                'fondo', v_mov, v_id, p_idempotency_key, auth.uid()
            );
        END LOOP;
    END IF;

    IF COALESCE(p_afecta_inventario, true)
       AND EXISTS (SELECT 1 FROM public.fdi_dat_compra_recepcion WHERE id_compra = p_id_compra) THEN
        SELECT COALESCE(sum(cantidad), 0) INTO v_qty_total
          FROM public.fdi_dat_compra_linea WHERE id_compra = p_id_compra;

        FOR v_link IN
            SELECT r.id, COALESCE(sum(rl.cantidad_recibida), 0) AS qty_link
              FROM public.fdi_dat_compra_recepcion r
              LEFT JOIN public.fdi_dat_compra_recepcion_linea rl
                ON rl.id_compra_recepcion = r.id
             WHERE r.id_compra = p_id_compra
             GROUP BY r.id
        LOOP
            v_share := CASE WHEN v_qty_total > 0
                            THEN round(v_monto * (v_link.qty_link / v_qty_total), 2)
                            ELSE 0 END;
            IF v_share <= 0 THEN
                CONTINUE;
            END IF;

            SELECT count(*), COALESCE(sum(b.cantidad_base), 0)
              INTO v_bases, v_base_tot
              FROM public.fn_fdi_compra_recepcion_bases(v_link.id) b;
            IF v_bases = 0 OR v_base_tot <= 0 THEN
                RAISE EXCEPTION 'La recepción % no tiene líneas con base para repartir el costo %',
                    v_link.id, v_id USING ERRCODE = '22023';
            END IF;

            WITH bases AS (
                SELECT b.id_recepcion_producto, b.id_producto, b.cantidad_base
                  FROM public.fn_fdi_compra_recepcion_bases(v_link.id) b
            ),
            tot AS (SELECT COALESCE(sum(cantidad_base), 0) AS total FROM bases),
            prorr AS (
                SELECT b.id_recepcion_producto, b.id_producto,
                       round(v_share * b.cantidad_base / NULLIF(t.total, 0), 2) AS monto
                  FROM bases b CROSS JOIN tot t
            ),
            destino AS (
                SELECT id_recepcion_producto FROM bases
                 ORDER BY cantidad_base DESC, id_recepcion_producto ASC LIMIT 1
            ),
            residuo AS (SELECT v_share - COALESCE(sum(monto), 0) AS r FROM prorr)
            INSERT INTO public.app_dat_recepcion_producto_costo (
                id_recepcion_producto, id_tipo_costo, monto_usd,
                monto_promedio_anterior, id_compra_recepcion, id_ajuste
            )
            SELECT p.id_recepcion_producto,
                   p_id_tipo_costo,
                   p.monto + CASE WHEN p.id_recepcion_producto = (SELECT id_recepcion_producto FROM destino)
                                  THEN (SELECT r FROM residuo) ELSE 0 END,
                   COALESCE((SELECT pc.monto_promedio_usd
                               FROM public.app_dat_producto_costo pc
                              WHERE pc.id_producto = p.id_producto
                                AND pc.id_tipo_costo = p_id_tipo_costo), 0),
                   v_link.id,
                   v_id
              FROM prorr p;
        END LOOP;

        FOR v_r IN
            SELECT c.monto_usd, rp.id_producto, rp.id_presentacion, rp.cantidad,
                   COALESCE((SELECT f.factor_rel
                               FROM public.fn_presentaciones_producto(rp.id_producto) f
                              WHERE f.id_presentacion = rp.id_presentacion), 1) AS factor
              FROM public.app_dat_recepcion_producto_costo c
              JOIN public.app_dat_recepcion_productos rp ON rp.id = c.id_recepcion_producto
             WHERE c.id_ajuste = v_id
        LOOP
            IF v_r.cantidad IS NULL OR v_r.cantidad <= 0 THEN
                CONTINUE;
            END IF;
            v_delta := round(v_r.monto_usd / (v_r.cantidad * COALESCE(v_r.factor, 1)), 6);
            IF v_delta = 0 THEN
                CONTINUE;
            END IF;
            SELECT f.id_presentacion INTO v_base
              FROM public.fn_presentaciones_producto(v_r.id_producto) f
             WHERE f.es_base LIMIT 1;
            IF v_base IS NULL THEN
                CONTINUE;
            END IF;
            UPDATE public.app_dat_producto_presentacion
               SET precio_promedio = COALESCE(precio_promedio, 0) + v_delta
             WHERE id = v_base;
            UPDATE public.app_dat_producto_presentacion pp
               SET precio_promedio = (SELECT COALESCE(ppb.precio_promedio, 0)
                                        FROM public.app_dat_producto_presentacion ppb
                                       WHERE ppb.id = v_base) * f.factor_rel
              FROM public.fn_presentaciones_producto(v_r.id_producto) f
             WHERE f.id_presentacion = pp.id
               AND pp.id_producto = v_r.id_producto;
        END LOOP;
    END IF;

    INSERT INTO public.fdi_hist_estado_compra
        (id_compra, id_tienda, estado_anterior, estado_nuevo, origen, motivo, created_by)
    VALUES (p_id_compra, v_c.id_tienda, v_c.estado, v_c.estado, 'automatico',
            format('Costo adicional de factura #%s por %s %s%s',
                   v_id, v_monto, v_c.moneda_total,
                   CASE WHEN v_c.modo_liquidacion = 'inversores'
                        THEN ' · pagaron ' || v_nombres
                        ELSE ' · pagado desde el fondo' END),
            auth.uid());

    RETURN jsonb_build_object(
        'status', 'ok',
        'id_ajuste', v_id,
        'id_compra', p_id_compra,
        'monto_capitalizado', v_monto,
        'estado', 'declarado',
        'total_financiado', (SELECT total_financiado FROM public.fdi_dat_compra WHERE id = p_id_compra));
END;
$$;

REVOKE ALL ON FUNCTION public.fn_fdi_compra_ajuste_agregar(bigint, bigint, text, numeric, text, boolean, uuid, jsonb, jsonb)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_fdi_compra_ajuste_agregar(bigint, bigint, text, numeric, text, boolean, uuid, jsonb, jsonb)
    TO authenticated, service_role;

COMMIT;

NOTIFY pgrst, 'reload schema';
