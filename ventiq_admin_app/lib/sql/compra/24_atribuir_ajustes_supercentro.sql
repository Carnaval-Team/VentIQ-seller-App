-- ============================================================================
-- Atribuye los costos posteriores sin inversor de Supercentro 1 (tienda 243).
--
-- Correr DESPUÉS de 24_ajuste_posterior_inversor.sql.
-- No toca aportes ni el fondo: no hubo pago de esos ajustes.
--
-- Compra #6 (id 13, Abundia): Seguro posterior 4 505,04 → 50 % Jorge, 50 % Dayan.
-- Compra #3 (id 10, Azhares): Importadora 769,00 y Flete 462,00 → tercios
-- iguales de Jorge, Dayan y Odeimys, que son quienes pagaron esa compra.
-- El centavo del 769,00 queda en Dayan.
--
-- El Seguro inicial de la #6 (ajuste 6, 13 399,00) ya está dentro de los
-- aportes. Este script no lo vuelve a repartir.
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF (SELECT count(*) FROM public.app_dat_tienda) < 100 THEN
        RAISE EXCEPTION 'Esta reparación es de main: hay pocas tiendas';
    END IF;
    IF to_regclass('public.fdi_dat_compra_ajuste_fuente') IS NULL THEN
        RAISE EXCEPTION 'Aplique antes 24_ajuste_posterior_inversor.sql';
    END IF;
END;
$pre$;

CREATE TEMP TABLE _rep_inv ON COMMIT DROP AS
SELECT max(i.id) FILTER (WHERE i.nombre = 'Jorge')   AS id_jorge,
       max(i.id) FILTER (WHERE i.nombre = 'Dayan')   AS id_dayan,
       max(i.id) FILTER (WHERE i.nombre = 'Odeimys') AS id_odeimys
  FROM public.fdi_dat_inversor i
 WHERE i.id_tienda = 243
   AND i.nombre IN ('Jorge', 'Dayan', 'Odeimys');

DO $inv$
DECLARE
    v_jorge bigint;
    v_dayan bigint;
    v_odeimys bigint;
BEGIN
    SELECT id_jorge, id_dayan, id_odeimys
      INTO v_jorge, v_dayan, v_odeimys
      FROM _rep_inv;
    IF v_jorge IS NULL OR v_dayan IS NULL OR v_odeimys IS NULL THEN
        RAISE EXCEPTION 'Falta Jorge, Dayan u Odeimys en la tienda 243';
    END IF;
    IF (SELECT count(*) FROM public.fdi_dat_inversor
         WHERE id_tienda = 243 AND nombre IN ('Jorge', 'Dayan', 'Odeimys')) <> 3 THEN
        RAISE EXCEPTION 'Hay más de un Jorge, Dayan u Odeimys en la tienda 243';
    END IF;
END;
$inv$;

DO $montos$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra
         WHERE id = 13 AND id_tienda = 243 AND numero_compra = 6
           AND modo_liquidacion = 'inversores' AND moneda_total = 'USD'
    ) THEN
        RAISE EXCEPTION 'La compra 13 no es la #6 de la tienda 243';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra
         WHERE id = 10 AND id_tienda = 243 AND numero_compra = 3
           AND modo_liquidacion = 'inversores' AND moneda_total = 'USD'
    ) THEN
        RAISE EXCEPTION 'La compra 10 no es la #3 de la tienda 243';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_ajuste
         WHERE id = 7 AND id_compra = 13 AND monto_capitalizado = 4505.04
           AND estado = 'declarado'
    ) THEN
        RAISE EXCEPTION 'El ajuste 7 ya no es el Seguro posterior de 4505.04';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_ajuste
         WHERE id = 4 AND id_compra = 10 AND monto_capitalizado = 769.00
           AND estado = 'declarado'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_ajuste
         WHERE id = 5 AND id_compra = 10 AND monto_capitalizado = 462.00
           AND estado = 'declarado'
    ) THEN
        RAISE EXCEPTION 'Los ajustes 4 y 5 de la compra #3 ya no cuadran';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_ajuste_fuente
         WHERE id_ajuste IN (4, 5, 7)
    ) THEN
        RAISE EXCEPTION 'Alguno de esos ajustes ya tiene inversor';
    END IF;
END;
$montos$;

INSERT INTO public.fdi_dat_compra_ajuste_fuente (
    id_tienda, id_ajuste, id_compra, id_inversor, moneda,
    monto, tasa_a_total, monto_eq_total
)
SELECT 243, v.id_ajuste, v.id_compra, v.id_inversor, 'USD',
       v.monto, 1, v.monto
  FROM _rep_inv i
  CROSS JOIN LATERAL (
        SELECT 7 AS id_ajuste, 13 AS id_compra, i.id_jorge AS id_inversor, 2252.52::numeric AS monto
        UNION ALL
        SELECT 7, 13, i.id_dayan, 2252.52
        UNION ALL
        SELECT 4, 10, i.id_jorge, 256.33
        UNION ALL
        SELECT 4, 10, i.id_dayan, 256.34
        UNION ALL
        SELECT 4, 10, i.id_odeimys, 256.33
        UNION ALL
        SELECT 5, 10, i.id_jorge, 154.00
        UNION ALL
        SELECT 5, 10, i.id_dayan, 154.00
        UNION ALL
        SELECT 5, 10, i.id_odeimys, 154.00
  ) v;

UPDATE public.fdi_dat_compra_ajuste
   SET estado = 'financiado'
 WHERE id IN (4, 5, 7)
   AND estado = 'declarado';

INSERT INTO public.fdi_hist_estado_compra (
    id_compra, id_tienda, estado_anterior, estado_nuevo, origen, motivo
)
VALUES
    (13, 243, 'pagada', 'pagada', 'manual',
     'Ajuste #7 atribuido 50-50: Jorge 2252.52 USD y Dayan 2252.52 USD'),
    (10, 243, 'pagada', 'pagada', 'manual',
     'Ajustes #4 y #5 atribuidos a tercios: Jorge, Dayan y Odeimys');

DO $cierre$
BEGIN
    IF (SELECT count(*) FROM public.fdi_dat_compra_ajuste_fuente WHERE id_ajuste = 7) <> 2
       OR (SELECT sum(monto_eq_total) FROM public.fdi_dat_compra_ajuste_fuente WHERE id_ajuste = 7) <> 4505.04
    THEN
        RAISE EXCEPTION 'El 50-50 de la compra #6 no cerró';
    END IF;
    IF (SELECT sum(monto_eq_total) FROM public.fdi_dat_compra_ajuste_fuente WHERE id_ajuste = 4) <> 769.00
       OR (SELECT sum(monto_eq_total) FROM public.fdi_dat_compra_ajuste_fuente WHERE id_ajuste = 5) <> 462.00
       OR (SELECT count(*) FROM public.fdi_dat_compra_ajuste_fuente WHERE id_ajuste IN (4, 5)) <> 6
    THEN
        RAISE EXCEPTION 'Los tercios de la compra #3 no cerraron';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_ajuste
         WHERE id IN (4, 5, 7) AND estado <> 'financiado'
    ) THEN
        RAISE EXCEPTION 'Quedó un ajuste sin pasar a financiado';
    END IF;
END;
$cierre$;

SELECT c.numero_compra,
       a.id AS id_ajuste,
       i.nombre AS inversor,
       f.monto_eq_total
  FROM public.fdi_dat_compra_ajuste_fuente f
  JOIN public.fdi_dat_compra_ajuste a ON a.id = f.id_ajuste
  JOIN public.fdi_dat_compra c ON c.id = f.id_compra
  JOIN public.fdi_dat_inversor i ON i.id = f.id_inversor AND i.id_tienda = f.id_tienda
 WHERE f.id_ajuste IN (4, 5, 7)
 ORDER BY c.numero_compra, a.id, i.nombre;

COMMIT;
