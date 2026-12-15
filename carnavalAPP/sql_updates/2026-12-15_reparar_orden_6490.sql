-- ============================================================================
-- Reparación: orden Carnaval 6490 -> operación de venta en Inventtia + stock
-- ============================================================================
-- Fecha: 2026-12-15
--
-- Caso
--   La orden 6490 (04/12/2026 09:01:09, Completado) quedó sin operación tipo 2
--   en public.app_dat_operaciones. Causa original: el trigger
--   trg_crear_operacion_orden corría con la función SECURITY INVOKER y la RLS
--   de app_dat_tienda (m01_tienda_leer) le ocultaba la tienda al comprador;
--   el trigger salía por CONTINUE sin crear nada. Ver
--   2026-12-04_01_fix_trigger_crear_operacion_carnaval_definer.sql.
--
--   El reproceso del 2026-12-04 13:30:52 (2026-12-04_04_...) reparó 7 órdenes
--   (6486, 6488, 6489, 6492, 6493, 6494, 6495 => operaciones 197444-197450).
--   La 6490 se quedó fuera porque a esa hora ya estaba en "Asignado" y
--   fn_reparar_operacion_orden_carnaval solo acepta
--   Creado / Pendiente de Pago / Nuevo / En Revision.
--
-- Qué hace este script (una transacción)
--   1) operación tipo Venta, id_carnaval_order = 6490, tienda 177
--   2) app_dat_operacion_venta  (importe = 153 379 CUP, es_pagada = true)
--   3) app_dat_pago_venta       (medio 1 = Efectivo, monto = 153 379)
--   4) app_dat_extraccion_productos (1 x Panel Solar MEYER BURGER 550w)
--   5) app_dat_inventario_productos (origen_cambio = 2, cantidad -1)
--   6) estado 1 (creada, 04/12 09:01) y estado 2 (completada, 04/12 16:31),
--      cada uno con su fecha real. No se usa
--      fn_registrar_cambio_estado_operacion porque siempre graba NOW() como
--      fecha del estado; para una venta de hace 11 días se reproduce el
--      historial con sus timestamps.
--
-- Decisiones
--   * La venta se registra con su fecha real: 2026-12-04 09:01:09.609072-05
--     en operación, venta, pago, extracción y estado 1, para que los reportes
--     de diciembre/día 4 cuadren.
--   * El movimiento de inventario se registra con fecha de HOY. No se puede
--     backdatear sin romper la cadena: entre el 4 y el 14 de diciembre hubo 5
--     movimientos posteriores del mismo producto y "stock actual" se lee de la
--     última fila por id. Por eso el ledger descuenta desde el stock vivo
--     (195 -> 194) y queda ligado a la extracción por id_extraccion.
--   * No se toca la orden, ni OrderDetails, ni status, ni notificaciones.
--
-- Requisitos
--   Ejecutar como postgres en el SQL Editor (autocommit). Idempotente: si ya
--   existe una operación para la orden, aborta sin escribir nada.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- PASO 1 — Estado actual (SOLO LECTURA). Revisar antes de ejecutar.
-- ----------------------------------------------------------------------------
SELECT o.id                                   AS orden,
       o.status                               AS estado_orden,
       o.created_at + o.created_time           AS fecha_venta,
       o.metodo_pago,
       o.total::numeric                        AS total_cup,
       d.id                                    AS detalle_id,
       d.product_id                            AS producto_carnaval,
       d.quantity,
       d.price::numeric                        AS precio_unitario,
       d.proveedor                             AS proveedor_carnaval,
       t.id                                    AS tienda_inventtia,
       t.denominacion                          AS tienda,
       (SELECT count(*) FROM public.app_dat_operaciones x
         WHERE x.id_carnaval_order = o.id)     AS operaciones_existentes
  FROM carnavalapp."Orders" o
  JOIN carnavalapp."OrderDetails" d ON d.order_id = o.id
  LEFT JOIN public.app_dat_tienda t ON t.id_tienda_carnaval = d.proveedor
 WHERE o.id = 6490;

SELECT ip.id, ip.cantidad_inicial, ip.cantidad_final, ip.id_ubicacion,
       ip.id_presentacion, ip.origen_cambio, ip.created_at
  FROM public.app_dat_inventario_productos ip
 WHERE ip.id_producto = 11042          -- Panel Solar MEYER BURGER 550w
 ORDER BY ip.id DESC, ip.created_at DESC
 LIMIT 5;


-- ----------------------------------------------------------------------------
-- PASO 2 — Reparación. Si cualquier comprobación falla, aborta y no escribe.
-- ----------------------------------------------------------------------------
BEGIN;

SET LOCAL lock_timeout     = '10s';
SET LOCAL statement_timeout = '120s';

DO $reparar$
DECLARE
    -- Identificadores del caso (verificados contra producción el 2026-12-15)
    c_orden         CONSTANT bigint      := 6490;
    c_tienda        CONSTANT bigint      := 177;      -- Carnaval Alimentos Surl RPT Escambray
    c_tpv           CONSTANT bigint      := 132;      -- VENTA ESCAMBRAY
    c_producto      CONSTANT bigint      := 11042;    -- Panel Solar MEYER BURGER 550w
    c_proveedor     CONSTANT bigint      := 38;       -- proveedor Carnaval -> tienda 177
    c_cliente       CONSTANT bigint      := 115765;   -- Maria de los Angeles Rabelo Raimundo
    c_tipo_venta    CONSTANT bigint      := 2;
    c_medio_pago    CONSTANT smallint    := 1;        -- Pago oferta (Efectivo)
    c_uuid_vendedor CONSTANT uuid        := '07e7727c-38ff-47ca-986d-fcad6ffd085d';
    c_fecha_venta   CONSTANT timestamptz := timestamptz '2026-12-04 09:01:09.609072-05';
    c_fecha_cierre  CONSTANT timestamptz := timestamptz '2026-12-04 16:31:19.353848-05';

    v_order      record;
    v_detalle    record;
    v_inv        record;
    v_op         bigint;
    v_extraccion bigint;
    v_mov        bigint;
    v_precio_of  numeric;
    v_importe    numeric;
    v_cantidad   numeric;
    v_lineas     integer;
    v_estados    integer;
    v_venta      numeric;
    v_pagos      numeric;
    v_final      numeric;
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor (current_user=%)', current_user;
    END IF;

    -- Orden -----------------------------------------------------------------
    SELECT * INTO v_order FROM carnavalapp."Orders" WHERE id = c_orden;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La orden % no existe', c_orden;
    END IF;
    IF v_order.status <> 'Completado' THEN
        RAISE EXCEPTION 'Se esperaba la orden % en Completado y está en %',
            c_orden, v_order.status;
    END IF;

    IF EXISTS (SELECT 1 FROM public.app_dat_operaciones x
                WHERE x.id_carnaval_order = c_orden) THEN
        RAISE EXCEPTION 'La orden % ya tiene operación; no se toca nada', c_orden;
    END IF;

    SELECT count(*) INTO v_lineas
      FROM carnavalapp."OrderDetails" d
     WHERE d.order_id = c_orden;
    IF v_lineas <> 1 THEN
        RAISE EXCEPTION 'Se esperaba 1 línea en la orden % y hay %', c_orden, v_lineas;
    END IF;

    SELECT * INTO v_detalle
      FROM carnavalapp."OrderDetails" d
     WHERE d.order_id = c_orden;

    IF v_detalle.proveedor IS DISTINCT FROM c_proveedor THEN
        RAISE EXCEPTION 'La línea es del proveedor % y se esperaba %',
            v_detalle.proveedor, c_proveedor;
    END IF;
    IF COALESCE(v_detalle.quantity, 0) <= 0 THEN
        RAISE EXCEPTION 'Cantidad inválida en la línea %: %',
            v_detalle.id, v_detalle.quantity;
    END IF;

    -- Catálogos --------------------------------------------------------------
    PERFORM 1 FROM public.app_dat_tienda t
     WHERE t.id = c_tienda AND t.id_tienda_carnaval = c_proveedor;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No existe la tienda % ligada al proveedor Carnaval %',
            c_tienda, c_proveedor;
    END IF;

    PERFORM 1 FROM public.app_dat_tpv t
     WHERE t.id = c_tpv AND t.id_tienda = c_tienda;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El TPV % no pertenece a la tienda %', c_tpv, c_tienda;
    END IF;

    PERFORM 1 FROM public.app_nom_tipo_operacion n
     WHERE n.id = c_tipo_venta AND n.denominacion ILIKE '%venta%';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No existe el tipo de operación Venta (%)', c_tipo_venta;
    END IF;

    PERFORM 1 FROM public.app_nom_medio_pago m WHERE m.id = c_medio_pago;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No existe el medio de pago %', c_medio_pago;
    END IF;

    PERFORM 1 FROM public.app_dat_clientes c WHERE c.id = c_cliente;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No existe el cliente %', c_cliente;
    END IF;

    -- Inventario -------------------------------------------------------------
    SELECT * INTO v_inv
      FROM public.app_dat_inventario_productos ip
     WHERE ip.id_producto = c_producto
     ORDER BY ip.id DESC, ip.created_at DESC
     LIMIT 1;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El producto % no tiene fila de inventario', c_producto;
    END IF;
    IF v_inv.id_presentacion IS NULL THEN
        RAISE EXCEPTION 'La última fila de inventario del producto % no tiene presentación',
            c_producto;
    END IF;

    v_cantidad := v_detalle.quantity::numeric;
    IF v_inv.cantidad_final < v_cantidad THEN
        RAISE EXCEPTION 'Stock insuficiente del producto %: hay % y se descuentan %',
            c_producto, v_inv.cantidad_final, v_cantidad;
    END IF;

    v_importe := round(v_detalle.price::numeric * v_cantidad, 2);

    SELECT pv.precio_venta_cup INTO v_precio_of
      FROM public.app_dat_precio_venta pv
     WHERE pv.id_producto = c_producto
       AND (pv.id_variante IS NULL OR pv.id_variante = 0)
       AND (pv.fecha_hasta IS NULL OR pv.fecha_hasta >= CURRENT_DATE)
     ORDER BY pv.fecha_desde DESC, pv.id DESC
     LIMIT 1;

    -- 1) Operación ----------------------------------------------------------
    INSERT INTO public.app_dat_operaciones
        (id_tipo_operacion, uuid, id_tienda, observaciones, created_at, id_carnaval_order)
    VALUES
        (c_tipo_venta, c_uuid_vendedor, c_tienda,
         'Venta desde orden ' || c_orden, c_fecha_venta, c_orden)
    RETURNING id INTO v_op;

    -- 2) Venta --------------------------------------------------------------
    INSERT INTO public.app_dat_operacion_venta
        (id_operacion, id_tpv, denominacion, codigo_promocion, id_promocion,
         id_cliente, importe_total, es_pagada, id_turno_apertura)
    VALUES
        (v_op, c_tpv, 'Venta desde orden ' || c_orden, NULL, NULL,
         c_cliente, v_importe, true, NULL);

    -- 3) Pago ---------------------------------------------------------------
    INSERT INTO public.app_dat_pago_venta
        (id_operacion_venta, id_medio_pago, monto, creado_por, tipo_pago, fecha_pago)
    VALUES
        (v_op, c_medio_pago, v_importe, c_uuid_vendedor, 1, c_fecha_venta);

    -- 4) Línea vendida ------------------------------------------------------
    INSERT INTO public.app_dat_extraccion_productos
        (id_operacion, id_producto, id_variante, id_opcion_variante, id_ubicacion,
         id_presentacion, cantidad, precio_unitario, sku_producto, sku_ubicacion,
         importe, importe_real, precio_oficial_venta)
    VALUES
        (v_op, c_producto, v_inv.id_variante, v_inv.id_opcion_variante,
         v_inv.id_ubicacion, v_inv.id_presentacion, v_cantidad,
         v_detalle.price::numeric, v_inv.sku_producto, v_inv.sku_ubicacion,
         v_importe, v_importe, v_precio_of)
    RETURNING id INTO v_extraccion;

    -- 5) Salida de inventario (fecha de la reparación, ver cabecera) --------
    INSERT INTO public.app_dat_inventario_productos
        (id_producto, id_variante, id_opcion_variante, id_ubicacion, id_presentacion,
         cantidad_inicial, sku_producto, sku_ubicacion, cantidad_final, origen_cambio,
         id_recepcion, id_extraccion, id_control, id_proveedor)
    VALUES
        (c_producto, v_inv.id_variante, v_inv.id_opcion_variante, v_inv.id_ubicacion,
         v_inv.id_presentacion, v_inv.cantidad_final, v_inv.sku_producto,
         v_inv.sku_ubicacion, v_inv.cantidad_final - v_cantidad, 2,
         NULL, v_extraccion, NULL, c_proveedor)
    RETURNING id INTO v_mov;

    -- 6) Estado 1 (creada), con la fecha de la venta ------------------------
    INSERT INTO public.app_dat_estado_operacion
        (id_operacion, estado, uuid, comentario, created_at)
    VALUES
        (v_op, 1, c_uuid_vendedor,
         'Reparado desde orden ' || c_orden || ' - Completado', c_fecha_venta);

    -- 7) Estado 2 (completada), con la fecha real de la compleción ---------
    --    El trigger fn_sincronizar_estado_orden_inverso se dispara (comentario
    --    NULL) pero no toca la orden: ya está en 'Completado'.
    INSERT INTO public.app_dat_estado_operacion
        (id_operacion, estado, uuid, comentario, created_at)
    VALUES
        (v_op, 2, c_uuid_vendedor, NULL, c_fecha_cierre);

    -- Verificación dentro de la misma transacción --------------------------
    SELECT count(*) INTO v_estados
      FROM public.app_dat_estado_operacion e
     WHERE e.id_operacion = v_op AND e.estado IN (1, 2);
    IF v_estados <> 2 THEN
        RAISE EXCEPTION 'La operación % no quedó con estados 1 y 2 (tiene % filas)',
            v_op, v_estados;
    END IF;

    SELECT v.importe_total INTO v_venta
      FROM public.app_dat_operacion_venta v
     WHERE v.id_operacion = v_op;
    IF v_venta IS DISTINCT FROM v_importe THEN
        RAISE EXCEPTION 'importe_total de la venta % (%) no coincide con %',
            v_op, v_venta, v_importe;
    END IF;

    SELECT COALESCE(sum(p.monto), 0) INTO v_pagos
      FROM public.app_dat_pago_venta p
     WHERE p.id_operacion_venta = v_op;
    IF v_pagos <> v_importe THEN
        RAISE EXCEPTION 'Los pagos de la venta % suman % y la venta es %',
            v_op, v_pagos, v_importe;
    END IF;

    SELECT ip.cantidad_final INTO v_final
      FROM public.app_dat_inventario_productos ip
     WHERE ip.id_producto = c_producto
     ORDER BY ip.id DESC, ip.created_at DESC
     LIMIT 1;
    IF v_final <> v_inv.cantidad_final - v_cantidad THEN
        RAISE EXCEPTION 'El stock final del producto % quedó en % y se esperaba %',
            c_producto, v_final, v_inv.cantidad_final - v_cantidad;
    END IF;

    RAISE NOTICE 'OK: orden % reparada', c_orden;
    RAISE NOTICE '    operacion      = %', v_op;
    RAISE NOTICE '    extraccion     = %', v_extraccion;
    RAISE NOTICE '    mov. inventario= % (stock % -> %)',
        v_mov, v_inv.cantidad_final, v_inv.cantidad_final - v_cantidad;
    RAISE NOTICE '    importe        = % CUP (medio %)', v_importe, c_medio_pago;
END;
$reparar$;

COMMIT;


-- ----------------------------------------------------------------------------
-- PASO 3 — Verificación posterior (SOLO LECTURA)
-- Reemplazar <op> con el id que salió en el RAISE NOTICE.
-- ----------------------------------------------------------------------------
SELECT o.id                              AS orden,
       o.status                          AS estado_orden,
       x.id                              AS operacion,
       x.created_at                      AS operacion_fecha,
       v.importe_total,
       v.es_pagada,
       (SELECT count(*) FROM public.app_dat_extraccion_productos e
         WHERE e.id_operacion = x.id)    AS lineas,
       (SELECT count(*) FROM public.app_dat_estado_operacion s
         WHERE s.id_operacion = x.id)    AS estados
  FROM carnavalapp."Orders" o
  JOIN public.app_dat_operaciones x ON x.id_carnaval_order = o.id
  LEFT JOIN public.app_dat_operacion_venta v ON v.id_operacion = x.id
 WHERE o.id = 6490;

SELECT ip.id, ip.cantidad_inicial, ip.cantidad_final, ip.origen_cambio,
       ip.id_extraccion, ip.id_proveedor, ip.created_at
  FROM public.app_dat_inventario_productos ip
 WHERE ip.id_producto = 11042
 ORDER BY ip.id DESC, ip.created_at DESC
 LIMIT 3;


-- ============================================================================
-- ROLLBACK MANUAL (solo si la verificación posterior sale mal)
-- Sustituir <op> y <extraccion> por los ids impresos en el RAISE NOTICE.
-- ============================================================================
-- BEGIN;
--   ALTER TABLE public.app_dat_estado_operacion DISABLE TRIGGER USER;
--   DELETE FROM public.app_dat_estado_operacion   WHERE id_operacion = <op>;
--   ALTER TABLE public.app_dat_estado_operacion ENABLE TRIGGER USER;
--   DELETE FROM public.app_dat_inventario_productos WHERE id_extraccion = <extraccion>;
--   DELETE FROM public.app_dat_extraccion_productos WHERE id = <extraccion>;
--   DELETE FROM public.app_dat_pago_venta           WHERE id_operacion_venta = <op>;
--   DELETE FROM public.app_dat_operacion_venta      WHERE id_operacion = <op>;
--   DELETE FROM public.app_dat_operaciones          WHERE id = <op>;
-- COMMIT;
