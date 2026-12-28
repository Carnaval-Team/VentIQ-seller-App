-- ============================================================================
-- Limpia compras, recepciones, inventario, ventas y liquidaciones FDI
-- de tienda 44 (Yoe Store) en newa.
-- Conserva: inversores, cuentas, producto Gasolina, TPV, config, tienda.
-- Solo newa. Irreversible.
-- ============================================================================

BEGIN;

DO $guard$
BEGIN
    IF (SELECT count(*) FROM public.app_dat_tienda) > 50 THEN
        RAISE EXCEPTION 'Esto parece producción (% tiendas). Abortado.',
            (SELECT count(*) FROM public.app_dat_tienda);
    END IF;
END;
$guard$;

CREATE TEMP TABLE _ops_t44 ON COMMIT DROP AS
    SELECT id FROM public.app_dat_operaciones WHERE id_tienda = 44;

CREATE TEMP TABLE _compras_t44 ON COMMIT DROP AS
    SELECT id FROM public.fdi_dat_compra WHERE id_tienda = 44;

CREATE TEMP TABLE _liq_t44 ON COMMIT DROP AS
    SELECT id FROM public.fdi_dat_liquidacion WHERE id_tienda = 44;

CREATE TEMP TABLE _prod_t44 ON COMMIT DROP AS
    SELECT id FROM public.app_dat_producto WHERE id_tienda = 44;

-- Triggers de negocio rechazan DELETE/UPDATE directo (aportes, producto-v1…).
ALTER TABLE public.fdi_dat_compra_aporte DISABLE TRIGGER USER;
ALTER TABLE public.fdi_dat_inversor_devolucion DISABLE TRIGGER USER;
ALTER TABLE public.fdi_dat_proveedor_credito DISABLE TRIGGER USER;
ALTER TABLE public.app_dat_extraccion_productos DISABLE TRIGGER USER;
ALTER TABLE public.app_dat_operacion_venta DISABLE TRIGGER USER;
ALTER TABLE public.app_dat_pago_venta DISABLE TRIGGER USER;
ALTER TABLE public.app_dat_pago_aplicacion DISABLE TRIGGER USER;
ALTER TABLE public.app_dat_inventario_productos DISABLE TRIGGER USER;
ALTER TABLE public.app_dat_recepcion_productos DISABLE TRIGGER USER;
ALTER TABLE public.app_dat_operaciones DISABLE TRIGGER USER;

-- -----------------------------------------------------------------------------
-- 1) Liquidaciones FDI + capital congelado + repartos + pagos a inversores (hijos primero)
-- -----------------------------------------------------------------------------
DELETE FROM public.fdi_dat_inversor_pago
 WHERE id_tienda = 44;

DELETE FROM public.fdi_dat_inversor_reparto
 WHERE id_tienda = 44
    OR id_detalle IN (
       SELECT d.id FROM public.fdi_dat_liquidacion_detalle d
        WHERE d.id_liquidacion IN (SELECT id FROM _liq_t44));

DELETE FROM public.fdi_dat_inversor_devolucion
 WHERE id_tienda = 44
    OR id_liquidacion IN (SELECT id FROM _liq_t44)
    OR id_compra_linea IN (
           SELECT l.id FROM public.fdi_dat_compra_linea l
            WHERE l.id_compra IN (SELECT id FROM _compras_t44));

DELETE FROM public.fdi_dat_venta_linea
 WHERE id_tienda = 44
    OR id_liquidacion IN (SELECT id FROM _liq_t44)
    OR id_compra_linea IN (
           SELECT l.id FROM public.fdi_dat_compra_linea l
            WHERE l.id_compra IN (SELECT id FROM _compras_t44));

DELETE FROM public.fdi_dat_combustible_venta
 WHERE id_tienda = 44
    OR id_producto IN (SELECT id FROM _prod_t44)
    OR id_liquidacion IN (SELECT id FROM _liq_t44);

DELETE FROM public.fdi_dat_liquidacion_combustible
 WHERE id_tienda = 44 OR id_liquidacion IN (SELECT id FROM _liq_t44);

DELETE FROM public.fdi_dat_liquidacion_orden
 WHERE id_liquidacion IN (SELECT id FROM _liq_t44);

DELETE FROM public.fdi_dat_liquidacion_detalle
 WHERE id_liquidacion IN (SELECT id FROM _liq_t44);

-- -----------------------------------------------------------------------------
-- 2) Compras FDI (hijos que referencian fdi_dat_movimiento van ANTES de borrar movimientos)
-- -----------------------------------------------------------------------------
DELETE FROM public.fdi_dat_recepcion_costo_fuente
 WHERE id_tienda = 44
    OR id_compra_recepcion IN (
       SELECT id FROM public.fdi_dat_compra_recepcion
        WHERE id_compra IN (SELECT id FROM _compras_t44))
    OR id_compra_linea IN (
       SELECT id FROM public.fdi_dat_compra_linea
        WHERE id_compra IN (SELECT id FROM _compras_t44));

DELETE FROM public.app_dat_recepcion_producto_costo
 WHERE id_compra_recepcion IN (
       SELECT id FROM public.fdi_dat_compra_recepcion
        WHERE id_compra IN (SELECT id FROM _compras_t44))
    OR id_ajuste IN (
       SELECT id FROM public.fdi_dat_compra_ajuste
        WHERE id_compra IN (SELECT id FROM _compras_t44));

DELETE FROM public.fdi_dat_compra_recepcion_linea
 WHERE id_tienda = 44
    OR id_compra_recepcion IN (
       SELECT id FROM public.fdi_dat_compra_recepcion
        WHERE id_compra IN (SELECT id FROM _compras_t44))
    OR id_compra_linea IN (
       SELECT id FROM public.fdi_dat_compra_linea
        WHERE id_compra IN (SELECT id FROM _compras_t44));

DELETE FROM public.fdi_dat_compra_recepcion
 WHERE id_tienda = 44 OR id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.fdi_dat_compra_reserva
 WHERE id_tienda = 44 OR id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.fdi_dat_compra_pago
 WHERE id_tienda = 44 OR id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.fdi_dat_compra_aporte
 WHERE id_tienda = 44 OR id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.fdi_dat_compra_ajuste
 WHERE id_tienda = 44 OR id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.fdi_dat_proveedor_credito
 WHERE id_tienda = 44 OR id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.fdi_hist_estado_compra
 WHERE id_tienda = 44 OR id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.imp_dat_factura
 WHERE id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.prv_dat_factura
 WHERE id_compra IN (SELECT id FROM _compras_t44);

DELETE FROM public.fdi_dat_compra_linea
 WHERE id_tienda = 44 OR id_compra IN (SELECT id FROM _compras_t44);

-- Ahora sí: todos los movimientos, transferencias, inversiones y conciliaciones del fondo
DELETE FROM public.fdi_dat_movimiento
 WHERE id_tienda = 44;

DELETE FROM public.fdi_dat_transferencia
 WHERE id_tienda = 44;

DELETE FROM public.fdi_dat_inversion_fuente
 WHERE id_inversion IN (SELECT id FROM public.fdi_dat_inversion WHERE id_tienda = 44);

DELETE FROM public.fdi_dat_inversion_recepcion
 WHERE id_inversion IN (SELECT id FROM public.fdi_dat_inversion WHERE id_tienda = 44)
    OR id_operacion IN (SELECT id FROM _ops_t44);

DELETE FROM public.fdi_hist_estado_inversion
 WHERE id_inversion IN (SELECT id FROM public.fdi_dat_inversion WHERE id_tienda = 44);

DELETE FROM public.fdi_dat_inversion
 WHERE id_tienda = 44;

DELETE FROM public.fdi_dat_conciliacion_ejecucion
 WHERE id_tienda = 44;

DELETE FROM public.fdi_dat_liquidacion
 WHERE id_tienda = 44;

DELETE FROM public.fdi_dat_compra
 WHERE id_tienda = 44;

-- Sub-libro combustible del producto de la tienda
DELETE FROM public.fdi_dat_combustible_movimiento
 WHERE id_tienda = 44 OR id_producto IN (SELECT id FROM _prod_t44);

-- -----------------------------------------------------------------------------
-- 3) Ventas / recepciones / operaciones de inventario
-- -----------------------------------------------------------------------------
DELETE FROM public.app_dat_pago_aplicacion
 WHERE id_pago IN (
       SELECT id FROM public.app_dat_pago_venta
        WHERE id_operacion_venta IN (SELECT id FROM _ops_t44))
    OR id_extraccion IN (
       SELECT id FROM public.app_dat_extraccion_productos
        WHERE id_operacion IN (SELECT id FROM _ops_t44));

DELETE FROM public.app_dat_pago_venta
 WHERE id_operacion_venta IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_movimiento_consignacion
 WHERE id_operacion_venta IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_operacion_venta
 WHERE id_operacion IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_consignacion_envio
 WHERE id_operacion_recepcion IN (SELECT id FROM _ops_t44)
    OR id_operacion_extraccion IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_producto_consignacion
 WHERE id_operacion_extraccion IN (SELECT id FROM _ops_t44)
    OR id_operacion_recepcion IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_cont_gastos
 WHERE id_tienda = 44
    OR origen_operacion IN (
       SELECT id FROM public.app_dat_recepcion_productos
        WHERE id_operacion IN (SELECT id FROM _ops_t44));

-- Inventario (stock del producto recepcionado)
DELETE FROM public.app_dat_inventario_productos
 WHERE id_lote IN (SELECT id FROM public.app_dat_lote WHERE id_tienda = 44)
    OR id_producto IN (SELECT id FROM _prod_t44)
    OR id_control IN (
       SELECT id FROM public.app_dat_control_productos
        WHERE id_operacion IN (SELECT id FROM _ops_t44))
    OR id_extraccion IN (
       SELECT id FROM public.app_dat_extraccion_productos
        WHERE id_operacion IN (SELECT id FROM _ops_t44))
    OR id_recepcion IN (
       SELECT id FROM public.app_dat_recepcion_productos
        WHERE id_operacion IN (SELECT id FROM _ops_t44))
    OR id_conversion IN (
       SELECT id FROM public.app_dat_conversion_presentacion
        WHERE id_operacion IN (SELECT id FROM _ops_t44))
    OR id_conversion_evento IN (
       SELECT id FROM public.app_dat_conversion_presentacion_evento
        WHERE id_operacion IN (SELECT id FROM _ops_t44));

DELETE FROM public.app_dat_ajuste_inventario
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_control_productos
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_extraccion_productos
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_extraccion_v2_solicitud
 WHERE id_tienda = 44 OR id_operacion IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_recepcion_producto_costo
 WHERE id_recepcion_producto IN (
       SELECT id FROM public.app_dat_recepcion_productos
        WHERE id_operacion IN (SELECT id FROM _ops_t44));

DELETE FROM public.fdi_dat_recepcion_costo_fuente
 WHERE id_recepcion_producto IN (
       SELECT id FROM public.app_dat_recepcion_productos
        WHERE id_operacion IN (SELECT id FROM _ops_t44));

DELETE FROM public.app_dat_recepcion_productos
 WHERE id_operacion IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_conversion_presentacion_pata
 WHERE id_conversion_evento IN (
       SELECT id FROM public.app_dat_conversion_presentacion_evento
        WHERE id_operacion IN (SELECT id FROM _ops_t44));
DELETE FROM public.app_dat_conversion_presentacion
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_conversion_presentacion_evento
 WHERE id_operacion IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_garantia_uso
 WHERE id_operacion_devolucion IN (SELECT id FROM _ops_t44)
    OR id_garantia_venta IN (
       SELECT id FROM public.app_dat_garantia_venta
        WHERE id_venta_original IN (SELECT id FROM _ops_t44));
DELETE FROM public.app_dat_garantia_venta
 WHERE id_venta_original IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_historial_pre_asignaciones
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_log_modificacion_orden
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_estado_operacion
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_operacion_extraccion
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_operacion_recepcion
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_operacion_transferencia
 WHERE id_operacion IN (SELECT id FROM _ops_t44)
    OR id_extraccion IN (SELECT id FROM _ops_t44)
    OR id_recepcion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_operacion_contabilizacion_historial
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_dat_operacion_offline_idempotencia
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_mkt_cliente_promociones
 WHERE id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.app_mkt_eventos_fidelizacion
 WHERE id_tienda = 44 OR id_operacion IN (SELECT id FROM _ops_t44);
DELETE FROM public.paqueteria_ordenes
 WHERE id_operacion IN (SELECT id FROM _ops_t44);

-- Turnos ligados a esas operaciones
CREATE TEMP TABLE _turnos_t44 ON COMMIT DROP AS
    SELECT id FROM public.app_dat_caja_turno
     WHERE id_tpv IN (SELECT id FROM public.app_dat_tpv WHERE id_tienda = 44)
        OR id_operacion_apertura IN (SELECT id FROM _ops_t44)
        OR id_operacion_cierre IN (SELECT id FROM _ops_t44);

DELETE FROM public.app_dat_entregas_parciales_caja
 WHERE id_turno IN (SELECT id FROM _turnos_t44);
DELETE FROM public.app_dat_turno_trabajadores
 WHERE id_turno IN (SELECT id FROM _turnos_t44);
DELETE FROM public.app_dat_caja_turno
 WHERE id IN (SELECT id FROM _turnos_t44);

DELETE FROM public.app_dat_comanda WHERE id_tienda = 44;
DELETE FROM public.app_dat_mesa_cuenta_abierta WHERE id_tienda = 44;

DELETE FROM public.app_dat_operaciones WHERE id_tienda = 44;

-- Saldos del fondo a cero (ya no hay movimientos de liq/compra)
UPDATE public.fdi_dat_saldo s
   SET saldo = 0, updated_at = now()
  FROM public.fdi_dat_cuenta c
 WHERE c.id = s.id_cuenta
   AND s.id_tienda = 44;

ALTER TABLE public.fdi_dat_compra_aporte ENABLE TRIGGER USER;
ALTER TABLE public.fdi_dat_inversor_devolucion ENABLE TRIGGER USER;
ALTER TABLE public.fdi_dat_proveedor_credito ENABLE TRIGGER USER;
ALTER TABLE public.app_dat_extraccion_productos ENABLE TRIGGER USER;
ALTER TABLE public.app_dat_operacion_venta ENABLE TRIGGER USER;
ALTER TABLE public.app_dat_pago_venta ENABLE TRIGGER USER;
ALTER TABLE public.app_dat_pago_aplicacion ENABLE TRIGGER USER;
ALTER TABLE public.app_dat_inventario_productos ENABLE TRIGGER USER;
ALTER TABLE public.app_dat_recepcion_productos ENABLE TRIGGER USER;
ALTER TABLE public.app_dat_operaciones ENABLE TRIGGER USER;

-- Verificación
DO $check$
DECLARE
    v_ops  int;
    v_comp int;
    v_liq  int;
    v_mov  int;
    v_trf  int;
    v_invf int;
    v_inv  int;
    v_pago int;
BEGIN
    SELECT count(*) INTO v_ops  FROM public.app_dat_operaciones WHERE id_tienda = 44;
    SELECT count(*) INTO v_comp FROM public.fdi_dat_compra      WHERE id_tienda = 44;
    SELECT count(*) INTO v_liq  FROM public.fdi_dat_liquidacion WHERE id_tienda = 44;
    SELECT count(*) INTO v_mov  FROM public.fdi_dat_movimiento  WHERE id_tienda = 44;
    SELECT count(*) INTO v_trf  FROM public.fdi_dat_transferencia WHERE id_tienda = 44;
    SELECT count(*) INTO v_invf FROM public.fdi_dat_inversion   WHERE id_tienda = 44;
    SELECT count(*) INTO v_pago FROM public.fdi_dat_inversor_pago WHERE id_tienda = 44;
    SELECT count(*) INTO v_inv
      FROM public.app_dat_inventario_productos
     WHERE id_producto IN (SELECT id FROM public.app_dat_producto WHERE id_tienda = 44);
    IF v_ops > 0 OR v_comp > 0 OR v_liq > 0 OR v_mov > 0 OR v_trf > 0 OR v_invf > 0 OR v_inv > 0 OR v_pago > 0 THEN
        RAISE EXCEPTION
            'Limpieza incompleta: ops=%, compras=%, liqs=%, movs=%, trf=%, inv_fdi=%, inv=%, pagos_inv=%',
            v_ops, v_comp, v_liq, v_mov, v_trf, v_invf, v_inv, v_pago;
    END IF;
END;
$check$;

COMMIT;
