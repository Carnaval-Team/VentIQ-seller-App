-- ============================================================================
-- Supercentro 1 (tienda 243): los costos cargados después del pago pasan a
-- costos adicionales de la factura, y el faltante lo cubren Jorge y Dayan
-- al 50 %.
--
-- Compra #3 (id 10): Importadora 769,00 + Flete 462,00 = 1 231,00
--   Jorge 615,50 · Dayan 615,50. Odeimys no entra en este faltante.
-- Compra #6 (id 13): Seguro posterior 4 505,04
--   Jorge 2 252,52 · Dayan 2 252,52.
-- El Seguro inicial de la #6 (13 399,00) ya estaba en los aportes originales.
--
-- Qué hace:
--   · Quita del historial las líneas «queda por financiar».
--   · Deja la fecha del ajuste en el alta de la compra.
--   · Devuelve la compra a «creada», recalcula el total con esos costos,
--     registra los aportes 50-50 y vuelve a pagar con los aportes.
--   · No mueve el fondo. Conserva los aportes que ya estaban.
--
-- No aplicar 24_atribuir_ajustes_supercentro.sql ni
-- 24_reparar_pagos_posteriores_jorge_dayan.sql junto con este.
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF (SELECT count(*) FROM public.app_dat_tienda) < 100 THEN
        RAISE EXCEPTION 'Esta reparación es de main: hay pocas tiendas';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_recepcion WHERE id_compra IN (10, 13)
    ) THEN
        RAISE EXCEPTION 'Alguna de las dos compras ya tiene recepción';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_pago
         WHERE id_compra IN (10, 13)
           AND origen IS DISTINCT FROM 'aporte'
    ) THEN
        RAISE EXCEPTION 'Hay un pago que no es aporte: revíselo a mano';
    END IF;
    IF (SELECT count(*) FROM public.fdi_dat_inversor
         WHERE id_tienda = 243 AND nombre IN ('Jorge', 'Dayan') AND activo) <> 2 THEN
        RAISE EXCEPTION 'Jorge y Dayan tienen que estar activos, uno de cada uno, en la tienda 243';
    END IF;
END;
$pre$;

DO $montos$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra
         WHERE id = 10 AND id_tienda = 243 AND numero_compra = 3
           AND estado = 'pagada' AND modo_liquidacion = 'inversores'
           AND total_financiado = 36660.00 AND total_ajustes = 1231.00
    ) THEN
        RAISE EXCEPTION 'La compra #3 ya no está en el estado esperado';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra
         WHERE id = 13 AND id_tienda = 243 AND numero_compra = 6
           AND estado = 'pagada' AND modo_liquidacion = 'inversores'
           AND total_financiado = 64357.75 AND total_ajustes = 17904.04
    ) THEN
        RAISE EXCEPTION 'La compra #6 ya no está en el estado esperado';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_ajuste
         WHERE id = 4 AND id_compra = 10 AND monto_capitalizado = 769.00
    ) OR NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_ajuste
         WHERE id = 5 AND id_compra = 10 AND monto_capitalizado = 462.00
    ) OR NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_ajuste
         WHERE id = 7 AND id_compra = 13 AND monto_capitalizado = 4505.04
    ) THEN
        RAISE EXCEPTION 'Los costos posteriores ya no cuadran';
    END IF;
    IF (SELECT coalesce(sum(monto_eq_total), 0) FROM public.fdi_dat_compra_aporte
         WHERE id_compra = 10 AND estado = 'aportado') <> 36660.00
       OR (SELECT coalesce(sum(monto_eq_total), 0) FROM public.fdi_dat_compra_aporte
            WHERE id_compra = 13 AND estado = 'aportado') <> 64357.75
    THEN
        RAISE EXCEPTION 'Los aportes actuales ya no cuadran';
    END IF;
END;
$montos$;

DELETE FROM public.fdi_dat_compra_pago
 WHERE id_compra IN (10, 13)
   AND origen = 'aporte';

UPDATE public.fdi_dat_compra
   SET estado = 'creada', updated_at = now()
 WHERE id IN (10, 13)
   AND estado = 'pagada';

UPDATE public.fdi_dat_compra_ajuste a
   SET created_at = c.created_at
  FROM public.fdi_dat_compra c
 WHERE c.id = a.id_compra
   AND a.id IN (4, 5, 7);

DELETE FROM public.fdi_hist_estado_compra
 WHERE id IN (24, 25, 32)
   AND motivo ILIKE '%queda por financiar%';

SELECT public.fn_fdi_compra_recalcular(10);
SELECT public.fn_fdi_compra_recalcular(13);

DO $aportes$
DECLARE
    v_jorge bigint;
    v_dayan bigint;
BEGIN
    SELECT id INTO v_jorge FROM public.fdi_dat_inversor
     WHERE id_tienda = 243 AND nombre = 'Jorge' AND activo;
    SELECT id INTO v_dayan FROM public.fdi_dat_inversor
     WHERE id_tienda = 243 AND nombre = 'Dayan' AND activo;

    PERFORM public.fn_fdi_compra_aporte_registrar(
        10, v_jorge, 'USD', 615.50, 1, 'anticipo', NULL, NULL,
        'Costo de factura 1231.00 repartido 50-50 con Dayan');
    PERFORM public.fn_fdi_compra_aporte_registrar(
        10, v_dayan, 'USD', 615.50, 1, 'anticipo', NULL, NULL,
        'Costo de factura 1231.00 repartido 50-50 con Jorge');

    PERFORM public.fn_fdi_compra_aporte_registrar(
        13, v_jorge, 'USD', 2252.52, 1, 'anticipo', NULL, NULL,
        'Costo de factura 4505.04 repartido 50-50 con Dayan');
    PERFORM public.fn_fdi_compra_aporte_registrar(
        13, v_dayan, 'USD', 2252.52, 1, 'anticipo', NULL, NULL,
        'Costo de factura 4505.04 repartido 50-50 con Jorge');
END;
$aportes$;

SELECT public.fn_fdi_compra_pagar(10);
SELECT public.fn_fdi_compra_pagar(13);

INSERT INTO public.fdi_hist_estado_compra (
    id_compra, id_tienda, estado_anterior, estado_nuevo, origen, motivo
)
VALUES
    (10, 243, 'pagada', 'pagada', 'manual',
     'Costos posteriores pasados a la factura; 1231.00 USD aportados 50-50 por Jorge y Dayan'),
    (13, 243, 'pagada', 'pagada', 'manual',
     'Seguro posterior pasado a la factura; 4505.04 USD aportados 50-50 por Jorge y Dayan');

DO $cierre$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_compra
         WHERE id = 10
           AND (estado <> 'pagada' OR total_financiado <> 37891.00
                OR costo_aterrizado <> 37891.00)
    ) OR EXISTS (
        SELECT 1 FROM public.fdi_dat_compra
         WHERE id = 13
           AND (estado <> 'pagada' OR total_financiado <> 68862.79
                OR costo_aterrizado <> 68862.79)
    ) THEN
        RAISE EXCEPTION 'Alguna compra no quedó pagada con el total de la factura';
    END IF;
    IF (SELECT coalesce(sum(monto_eq_total), 0) FROM public.fdi_dat_compra_aporte
         WHERE id_compra = 10 AND estado = 'aportado') <> 37891.00
       OR (SELECT coalesce(sum(monto_eq_total), 0) FROM public.fdi_dat_compra_aporte
            WHERE id_compra = 13 AND estado = 'aportado') <> 68862.79
    THEN
        RAISE EXCEPTION 'Los aportes no cubren el total de la factura';
    END IF;
    IF (SELECT coalesce(sum(a.monto_eq_total), 0)
          FROM public.fdi_dat_compra_aporte a
          JOIN public.fdi_dat_inversor i ON i.id = a.id_inversor
         WHERE a.id_compra = 10 AND a.estado = 'aportado' AND i.nombre = 'Odeimys') <> 12220.00
    THEN
        RAISE EXCEPTION 'El aporte de Odeimys en la compra #3 cambió';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_hist_estado_compra
         WHERE id_compra IN (10, 13)
           AND motivo ILIKE '%queda por financiar%'
    ) THEN
        RAISE EXCEPTION 'Sigue el rastro de costo posterior en el historial';
    END IF;
END;
$cierre$;

SELECT c.numero_compra,
       c.estado,
       c.total_financiado,
       i.nombre AS inversor,
       sum(a.monto_eq_total) AS aportado
  FROM public.fdi_dat_compra c
  JOIN public.fdi_dat_compra_aporte a ON a.id_compra = c.id AND a.estado = 'aportado'
  JOIN public.fdi_dat_inversor i ON i.id = a.id_inversor AND i.id_tienda = a.id_tienda
 WHERE c.id IN (10, 13)
 GROUP BY c.numero_compra, c.estado, c.total_financiado, i.nombre
 ORDER BY c.numero_compra, i.nombre;

COMMIT;
