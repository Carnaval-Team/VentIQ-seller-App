-- ============================================================================
-- Reparación: costos posteriores sin inversor, 50 % Jorge y 50 % Dayan.
--
-- Correr DESPUÉS de verify/24_pagos_posteriores_sin_inversor.sql y DESPUÉS de
-- 24_ajuste_posterior_inversor.sql (hace falta la tabla de fuentes).
--
-- Aborta si no encuentra exactamente una tienda con un Jorge y un Dayan, o si
-- no hay exactamente dos compras candidatas. No inventa otras tiendas.
--
-- Cada pago posterior sin inversor se parte en dos fuentes iguales. El
-- remanente de un centavo va a Dayan. Si el pago salió de una cuenta sin
-- inversor, se devuelve ese importe a la cuenta y no se vuelve a descontar:
-- el capital queda en las fuentes, no en un segundo débito.
-- ============================================================================

BEGIN;

DO $pre$
BEGIN
    IF to_regclass('public.fdi_dat_compra_ajuste_fuente') IS NULL THEN
        RAISE EXCEPTION 'Aplique antes 24_ajuste_posterior_inversor.sql';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'fdi_dat_compra_ajuste'
           AND column_name = 'id_inversor'
    ) THEN
        RAISE EXCEPTION 'Falta fdi_dat_compra_ajuste.id_inversor';
    END IF;
END;
$pre$;

CREATE TEMP TABLE _rep_tienda ON COMMIT DROP AS
SELECT i.id_tienda
  FROM public.fdi_dat_inversor i
 WHERE i.nombre ILIKE '%jorge%'
    OR i.nombre ILIKE '%dayan%'
    OR i.nombre ILIKE '%dayán%'
 GROUP BY i.id_tienda
HAVING count(*) FILTER (WHERE i.nombre ILIKE '%jorge%') = 1
   AND count(*) FILTER (WHERE i.nombre ILIKE '%dayan%' OR i.nombre ILIKE '%dayán%') = 1;

DO $tienda$
BEGIN
    IF (SELECT count(*) FROM _rep_tienda) <> 1 THEN
        RAISE EXCEPTION 'Se esperaba una sola tienda con Jorge y Dayan; hay %',
            (SELECT count(*) FROM _rep_tienda);
    END IF;
END;
$tienda$;

CREATE TEMP TABLE _rep_inv ON COMMIT DROP AS
SELECT i.id_tienda,
       max(i.id) FILTER (WHERE i.nombre ILIKE '%jorge%') AS id_jorge,
       max(i.id) FILTER (WHERE i.nombre ILIKE '%dayan%' OR i.nombre ILIKE '%dayán%') AS id_dayan
  FROM public.fdi_dat_inversor i
  JOIN _rep_tienda t ON t.id_tienda = i.id_tienda
 GROUP BY i.id_tienda;

CREATE TEMP TABLE _rep_pago ON COMMIT DROP AS
SELECT p.id AS id_pago,
       p.id_compra,
       p.id_tienda,
       p.id_ajuste,
       p.monto,
       p.moneda,
       p.tasa_a_total,
       p.monto_eq_total,
       p.id_cuenta,
       p.id_medio_pago,
       p.id_movimiento,
       p.origen,
       c.numero_compra,
       c.modo_liquidacion,
       c.moneda_total,
       a.monto_capitalizado
  FROM public.fdi_dat_compra_pago p
  JOIN public.fdi_dat_compra c ON c.id = p.id_compra
  JOIN _rep_tienda t ON t.id_tienda = c.id_tienda
  JOIN public.fdi_dat_compra_ajuste a ON a.id = p.id_ajuste
  LEFT JOIN public.fdi_dat_cuenta cu ON cu.id = p.id_cuenta
 WHERE p.id_ajuste IS NOT NULL
   AND (cu.id_inversor IS NULL OR a.id_inversor IS NULL);

DO $compras$
BEGIN
    IF (SELECT count(DISTINCT id_compra) FROM _rep_pago) <> 2 THEN
        RAISE EXCEPTION 'Se esperaban 2 compras con pago posterior sin inversor; hay %',
            (SELECT count(DISTINCT id_compra) FROM _rep_pago);
    END IF;
    IF EXISTS (
        SELECT 1 FROM _rep_pago
         WHERE monto_eq_total IS NULL OR monto_eq_total <= 0
    ) THEN
        RAISE EXCEPTION 'Hay un pago posterior sin importe';
    END IF;
    IF EXISTS (
        SELECT 1
          FROM public.fdi_dat_compra_ajuste_fuente f
          JOIN _rep_pago p ON p.id_ajuste = f.id_ajuste
    ) THEN
        RAISE EXCEPTION 'Alguno de esos ajustes ya tiene fuente de inversor';
    END IF;
END;
$compras$;

-- El ajuste queda a nombre de los dos: no se puede poner un solo id_inversor
-- cuando el trato es 50-50. Las fuentes son las que nombran a cada uno.
INSERT INTO public.fdi_dat_compra_ajuste_fuente (
    id_tienda, id_ajuste, id_compra, id_inversor, moneda,
    monto, tasa_a_total, monto_eq_total
)
SELECT p.id_tienda,
       p.id_ajuste,
       p.id_compra,
       v.id_inversor,
       COALESCE(p.moneda, p.moneda_total),
       v.monto,
       COALESCE(p.tasa_a_total, 1),
       v.monto
  FROM _rep_pago p
  JOIN _rep_inv i ON i.id_tienda = p.id_tienda
  CROSS JOIN LATERAL (
        SELECT i.id_jorge AS id_inversor,
               round(p.monto_eq_total / 2, 2) AS monto
        UNION ALL
        SELECT i.id_dayan,
               p.monto_eq_total - round(p.monto_eq_total / 2, 2)
  ) v;

-- Si el pago salió del fondo desde una cuenta sin inversor, se devuelve.
-- El pago se conserva como rastro; la vista de capital no debe sumarlo otra
-- vez. Se marca el origen del ajuste y se deja el movimiento de reversa.
DO $devolver$
DECLARE
    r record;
    v_mov bigint;
BEGIN
    FOR r IN
        SELECT * FROM _rep_pago
         WHERE origen = 'fondo'
           AND id_cuenta IS NOT NULL
           AND id_movimiento IS NOT NULL
    LOOP
        v_mov := public._fdi_aplicar_movimiento(
            r.id_tienda,
            r.id_cuenta,
            r.id_medio_pago,
            r.moneda,
            r.monto,
            'devolucion_compra',
            p_observacion := format(
                'Reversa pago posterior #%s compra #%s: capital 50-50 Jorge/Dayan',
                r.id_pago, r.numero_compra),
            p_id_compra := r.id_compra,
            p_tasa := COALESCE(r.tasa_a_total, 1)
        );
    END LOOP;
END;
$devolver$;

-- La vista ignora el pago de fondo cuando el ajuste ya tiene fuentes, así
-- el capital no se cuenta dos veces. El pago se deja como rastro.

DO $post$
DECLARE
    v_mal integer;
BEGIN
    SELECT count(*) INTO v_mal
      FROM (
        SELECT p.id_ajuste
          FROM _rep_pago p
          JOIN public.fdi_dat_compra_ajuste_fuente f ON f.id_ajuste = p.id_ajuste
         GROUP BY p.id_ajuste, p.monto_eq_total
        HAVING abs(sum(f.monto_eq_total) - p.monto_eq_total) > 0.001
            OR count(*) <> 2
      ) x;
    IF v_mal > 0 THEN
        RAISE EXCEPTION 'El 50-50 no cerró en % ajustes', v_mal;
    END IF;
END;
$post$;

SELECT c.numero_compra,
       a.id AS id_ajuste,
       i.nombre AS inversor,
       f.monto_eq_total
  FROM public.fdi_dat_compra_ajuste_fuente f
  JOIN public.fdi_dat_compra_ajuste a ON a.id = f.id_ajuste
  JOIN public.fdi_dat_compra c ON c.id = f.id_compra
  JOIN public.fdi_dat_inversor i ON i.id = f.id_inversor AND i.id_tienda = f.id_tienda
  JOIN _rep_pago p ON p.id_ajuste = f.id_ajuste
 ORDER BY c.numero_compra, i.nombre;

COMMIT;
