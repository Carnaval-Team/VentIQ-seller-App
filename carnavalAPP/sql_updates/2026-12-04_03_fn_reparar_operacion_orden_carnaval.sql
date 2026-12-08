-- ============================================================================
-- Función de reparación: crear la operación de Inventtia para una orden
-- de Carnaval que quedó sin ella.
-- ============================================================================
-- Uso:
--   SELECT carnavalapp.fn_reparar_operacion_orden_carnaval(6493, true);   -- simula
--   SELECT carnavalapp.fn_reparar_operacion_orden_carnaval(6493, false);  -- aplica
--
-- Características
--   * SECURITY DEFINER: corre como postgres para escribir en public sin RLS.
--   * Idempotente: si ya existe una operación tipo 2 con id_carnaval_order,
--     no hace nada y devuelve ya_existia_operacion.
--   * Respeta el estado: solo procesa los estados que el trigger original
--     acepta (Creado, Pendiente de Pago, Nuevo, En Revision). Una orden
--     Cancelada devuelve ok=false y no crea nada.
--   * Reproduce el alta completa: operación, venta, pago, extracciones,
--     movimiento de inventario (origen_cambio = 2) y estado 1.
--   * Reutiliza un cliente existente por teléfono o email antes de crear otro
--     (el trigger original crea uno nuevo por cada línea: no repetimos eso).
--   * Diferencia deliberada con el trigger: NO borra líneas de OrderDetails
--     cuando el stock del ERP es 0; simplemente omite esa extracción. Una
--     reparación no debe modificar el pedido del cliente.
--   * No envía notificaciones, para no spamear al vendedor al reprocesar.
--
-- Es una utilidad temporal. Cuando el reproceso esté validado, se puede:
--   DROP FUNCTION carnavalapp.fn_reparar_operacion_orden_carnaval(bigint, boolean);
-- ============================================================================

CREATE OR REPLACE FUNCTION carnavalapp.fn_reparar_operacion_orden_carnaval(
    p_order_id bigint,
    p_dry_run  boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, carnavalapp, pg_temp
AS $fn$
DECLARE
    v_order        record;
    v_user         record;
    v_es_paqueteria boolean;
    v_tipo         bigint;
    v_cliente      bigint;
    v_uuid_op      uuid;
    v_proveedor    bigint;
    v_tienda       bigint;
    v_tpv          bigint;
    v_almacen      bigint;
    v_config       jsonb;
    v_tpv_cfg      bigint;
    v_vend_uuid    uuid;
    v_op           bigint;
    v_importe      numeric;
    v_medio        smallint;
    v_linea        record;
    v_producto     bigint;
    v_nombre       text;
    v_precio_of    numeric;
    v_inv          record;
    v_tiene_inv    boolean;
    v_cant         numeric;
    v_cant_real    numeric;
    v_stock        numeric;
    v_extraccion   bigint;
    v_pres         bigint;
    v_nueva        numeric;
    v_detalle      text;
    v_ops          jsonb := '[]'::jsonb;
    v_existente    bigint;
    v_lineas       integer;
    v_extracciones integer;
BEGIN
    SELECT * INTO v_order FROM carnavalapp."Orders" WHERE id = p_order_id;
    IF v_order IS NULL THEN
        RETURN jsonb_build_object('order_id', p_order_id, 'ok', false,
                                  'motivo', 'orden inexistente');
    END IF;

    IF v_order.status NOT IN ('Creado', 'Pendiente de Pago', 'Nuevo', 'En Revision') THEN
        RETURN jsonb_build_object('order_id', p_order_id, 'ok', false,
                                  'motivo', 'estado no procesable: ' || v_order.status);
    END IF;

    SELECT id INTO v_existente
      FROM public.app_dat_operaciones
     WHERE id_carnaval_order = p_order_id
       AND id_tipo_operacion = 2
     LIMIT 1;

    IF v_existente IS NOT NULL THEN
        RETURN jsonb_build_object('order_id', p_order_id, 'ok', true,
                                  'ya_existia_operacion', v_existente);
    END IF;

    SELECT * INTO v_user FROM carnavalapp."Usuarios" WHERE id = v_order.user_id;
    IF v_user IS NULL THEN
        RETURN jsonb_build_object('order_id', p_order_id, 'ok', false,
                                  'motivo', 'usuario de la orden inexistente');
    END IF;

    SELECT id INTO v_tipo
      FROM public.app_nom_tipo_operacion
     WHERE denominacion ILIKE '%venta%'
     LIMIT 1;
    IF v_tipo IS NULL THEN
        RETURN jsonb_build_object('order_id', p_order_id, 'ok', false,
                                  'motivo', 'sin tipo de operacion "venta"');
    END IF;

    v_es_paqueteria := COALESCE(
        v_order.paqueteria IS NOT NULL
        AND v_order.paqueteria <> 'null'::jsonb
        AND jsonb_typeof(v_order.paqueteria) = 'object'
        AND v_order.paqueteria <> '{}'::jsonb,
        false);

    -- Cliente: reutilizar por teléfono o email antes de crear otro.
    SELECT id INTO v_cliente
      FROM public.app_dat_clientes
     WHERE (v_user.telefono IS NOT NULL AND telefono = v_user.telefono)
        OR (v_user.email IS NOT NULL AND v_user.email <> ''
            AND lower(email) = lower(v_user.email))
     ORDER BY id
     LIMIT 1;

    FOR v_proveedor IN
        SELECT DISTINCT od.proveedor
          FROM carnavalapp."OrderDetails" od
         WHERE od.order_id = p_order_id
           AND od.proveedor IS NOT NULL
         ORDER BY 1
    LOOP
        SELECT id INTO v_tienda
          FROM public.app_dat_tienda
         WHERE id_tienda_carnaval = v_proveedor
         LIMIT 1;

        IF v_tienda IS NULL THEN
            v_ops := v_ops || jsonb_build_object(
                'proveedor', v_proveedor, 'ok', false,
                'motivo', 'proveedor sin tienda Inventtia (app_dat_tienda.id_tienda_carnaval)');
            CONTINUE;
        END IF;

        SELECT COALESCE(SUM(od.price::numeric * COALESCE(od.quantity, 1)), 0),
               count(*)
          INTO v_importe, v_lineas
          FROM carnavalapp."OrderDetails" od
         WHERE od.order_id = p_order_id
           AND od.proveedor = v_proveedor;

        IF p_dry_run THEN
            v_ops := v_ops || jsonb_build_object(
                'proveedor', v_proveedor, 'tienda', v_tienda,
                'lineas', v_lineas, 'importe', v_importe,
                'accion', 'crearia');
            CONTINUE;
        END IF;

        -- uuid de la operación: vendedor configurado o el comprador.
        v_uuid_op  := v_user.uuid;
        v_tpv_cfg  := NULL;
        v_vend_uuid := NULL;

        SELECT tpv_trabajador_encargado_carnaval INTO v_config
          FROM public.app_dat_configuracion_tienda
         WHERE id_tienda = v_tienda;

        IF v_config IS NOT NULL THEN
            v_tpv_cfg   := (v_config ->> 'tpv_id')::bigint;
            v_vend_uuid := (v_config ->> 'app_dat_vendedor_uuid')::uuid;
            IF v_vend_uuid IS NOT NULL THEN
                v_uuid_op := v_vend_uuid;
            END IF;
        END IF;

        IF v_tpv_cfg IS NOT NULL THEN
            v_tpv := v_tpv_cfg;
        ELSE
            SELECT id INTO v_tpv
              FROM public.app_dat_tpv
             WHERE id_tienda = v_tienda
             LIMIT 1;

            IF v_tpv IS NULL THEN
                INSERT INTO public.app_dat_almacen
                    (id_tienda, denominacion, direccion, ubicacion)
                VALUES
                    (v_tienda, 'Almacen para vender en carnaval', NULL, NULL)
                RETURNING id INTO v_almacen;

                INSERT INTO public.app_dat_tpv
                    (id_tienda, id_almacen, denominacion)
                VALUES
                    (v_tienda, v_almacen, 'TPV de venta carnaval')
                RETURNING id INTO v_tpv;
            END IF;
        END IF;

        IF v_cliente IS NULL THEN
            INSERT INTO public.app_dat_clientes
                (codigo_cliente, tipo_cliente, nombre_completo,
                 email, telefono, activo)
            VALUES
                ('CLI' || upper(substring(md5(random()::text) from 1 for 12)), 1,
                 COALESCE(v_user.name, 'Cliente App Carnaval'),
                 CASE WHEN v_user.email ~* '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'
                      THEN v_user.email ELSE NULL END,
                 v_user.telefono, true)
            RETURNING id INTO v_cliente;
        END IF;

        INSERT INTO public.app_dat_operaciones
            (id_tipo_operacion, uuid, id_tienda, observaciones,
             created_at, id_carnaval_order)
        VALUES
            (v_tipo, v_uuid_op, v_tienda,
             'Venta desde orden ' || p_order_id,
             now(), p_order_id)
        RETURNING id INTO v_op;

        INSERT INTO public.app_dat_operacion_venta
            (id_operacion, id_tpv, denominacion, codigo_promocion,
             id_promocion, id_cliente, importe_total, es_pagada,
             id_turno_apertura)
        VALUES
            (v_op, v_tpv, 'Venta desde orden ' || p_order_id,
             NULL, NULL, v_cliente, v_importe, true, NULL);

        v_medio := CASE WHEN v_order.metodo_pago ILIKE 'Efectivo' THEN 1 ELSE 4 END;

        INSERT INTO public.app_dat_pago_venta
            (id_operacion_venta, id_medio_pago, monto, creado_por, tipo_pago)
        VALUES
            (v_op, v_medio, v_importe, v_uuid_op, 1);

        v_detalle      := '';
        v_extracciones := 0;

        FOR v_linea IN
            SELECT od.*
              FROM carnavalapp."OrderDetails" od
             WHERE od.order_id = p_order_id
               AND od.proveedor = v_proveedor
             ORDER BY od.id
        LOOP
            SELECT id, denominacion
              INTO v_producto, v_nombre
              FROM public.app_dat_producto
             WHERE id_vendedor_app = v_linea.product_id
             LIMIT 1;

            IF v_producto IS NULL THEN
                CONTINUE;
            END IF;

            SELECT pv.precio_venta_cup INTO v_precio_of
              FROM public.app_dat_precio_venta pv
             WHERE pv.id_producto = v_producto
               AND (pv.id_variante IS NULL OR pv.id_variante = 0)
               AND (pv.fecha_hasta IS NULL OR pv.fecha_hasta >= CURRENT_DATE)
             ORDER BY pv.fecha_desde DESC
             LIMIT 1;

            v_cant     := COALESCE(v_linea.quantity, 1);
            v_tiene_inv := false;
            v_inv       := NULL;

            DECLARE
                v_ubicacion bigint;
            BEGIN
                SELECT id_ubicacion INTO v_ubicacion
                  FROM public.relation_products_carnaval
                 WHERE id_producto = v_producto
                   AND id_producto_carnaval = v_linea.product_id
                 LIMIT 1;

                IF v_ubicacion IS NOT NULL THEN
                    SELECT * INTO v_inv
                      FROM public.app_dat_inventario_productos
                     WHERE id_producto = v_producto
                       AND id_ubicacion = v_ubicacion
                     ORDER BY id DESC, created_at DESC
                     LIMIT 1;
                    v_tiene_inv := FOUND;
                ELSE
                    SELECT * INTO v_inv
                      FROM public.app_dat_inventario_productos
                     WHERE id_producto = v_producto
                     ORDER BY id DESC, created_at DESC
                     LIMIT 1;
                    v_tiene_inv := FOUND;
                END IF;
            END;

            IF v_es_paqueteria THEN
                v_cant_real := v_cant;
            ELSE
                v_stock := COALESCE(v_inv.cantidad_final, 0);
                IF v_stock <= 0 THEN
                    CONTINUE;   -- no hay stock en el ERP: no se crea extracción
                END IF;
                v_cant_real := LEAST(v_cant, v_stock);
            END IF;

            IF NOT v_tiene_inv AND NOT v_es_paqueteria THEN
                CONTINUE;
            END IF;

            INSERT INTO public.app_dat_extraccion_productos
                (id_operacion, id_producto, id_variante, id_opcion_variante,
                 id_ubicacion, id_presentacion, cantidad, precio_unitario,
                 sku_producto, sku_ubicacion, importe, importe_real,
                 precio_oficial_venta)
            VALUES
                (v_op, v_producto,
                 CASE WHEN v_inv IS NULL THEN NULL ELSE v_inv.id_variante END,
                 CASE WHEN v_inv IS NULL THEN NULL ELSE v_inv.id_opcion_variante END,
                 CASE WHEN v_inv IS NULL THEN NULL ELSE v_inv.id_ubicacion END,
                 CASE WHEN v_inv IS NULL THEN NULL ELSE v_inv.id_presentacion END,
                 v_cant_real, v_linea.price,
                 CASE WHEN v_inv IS NULL THEN NULL ELSE v_inv.sku_producto END,
                 CASE WHEN v_inv IS NULL THEN NULL ELSE v_inv.sku_ubicacion END,
                 v_linea.price * v_cant_real,
                 v_linea.price * v_cant_real,
                 v_precio_of)
            RETURNING id INTO v_extraccion;

            IF NOT v_es_paqueteria AND v_tiene_inv THEN
                v_nueva := GREATEST(0, v_inv.cantidad_final - v_cant_real);

                IF v_inv.id_presentacion IS NULL THEN
                    SELECT id INTO v_pres
                      FROM public.app_dat_producto_presentacion
                     WHERE id_producto = v_producto
                     ORDER BY id ASC
                     LIMIT 1;
                    IF v_pres IS NULL THEN
                        CONTINUE;
                    END IF;
                ELSE
                    v_pres := v_inv.id_presentacion;
                END IF;

                BEGIN
                    INSERT INTO public.app_dat_inventario_productos
                        (id_producto, id_variante, id_opcion_variante, id_ubicacion,
                         id_presentacion, cantidad_inicial, sku_producto, sku_ubicacion,
                         cantidad_final, origen_cambio, id_recepcion, id_extraccion,
                         id_control, id_proveedor)
                    VALUES
                        (v_producto, v_inv.id_variante, v_inv.id_opcion_variante,
                         v_inv.id_ubicacion, v_pres, v_inv.cantidad_final,
                         v_inv.sku_producto, v_inv.sku_ubicacion, v_nueva,
                         2, NULL, v_extraccion, NULL, v_proveedor);
                EXCEPTION WHEN OTHERS THEN
                    NULL;   -- mismo criterio que el trigger original
                END;
            END IF;

            v_extracciones := v_extracciones + 1;
            v_detalle := v_detalle || E'\n- ' || v_nombre
                      || ' (x' || v_cant_real || ')';
        END LOOP;

        INSERT INTO public.app_dat_estado_operacion
            (id_operacion, estado, uuid, comentario)
        VALUES
            (v_op, 1, v_uuid_op,
             'Reparado desde orden ' || p_order_id || ' - ' || v_order.status);

        v_ops := v_ops || jsonb_build_object(
            'proveedor', v_proveedor,
            'tienda', v_tienda,
            'operacion', v_op,
            'lineas', v_lineas,
            'extracciones', v_extracciones,
            'importe', v_importe);
    END LOOP;

    RETURN jsonb_build_object(
        'order_id', p_order_id,
        'ok', true,
        'dry_run', p_dry_run,
        'resultado', v_ops);
END;
$fn$;

-- Verificación de la firma
SELECT p.proname, p.prosecdef, p.proconfig
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname = 'carnavalapp'
   AND p.proname = 'fn_reparar_operacion_orden_carnaval';