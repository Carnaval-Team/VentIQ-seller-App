-- Revierte solo la vista de capital a la forma de 14.
-- No borra fuentes ya escritas ni la columna id_inversor: son rastro del aporte.
-- Las funciones nuevas se quedan; el cliente viejo deja de mandar p_id_inversor
-- y la firma de 8 argumentos lo acepta en NULL solo si la tienda no tiene inversores.

BEGIN;

CREATE OR REPLACE VIEW public.fdi_v_aporte_linea AS
WITH fuentes AS (
    SELECT 'aporte'::text AS via,
           a.id AS id_fuente,
           a.id AS id_aporte,
           NULL::bigint AS id_pago,
           a.id_compra,
           a.id_tienda,
           a.id_inversor,
           a.moneda,
           a.tasa_a_total,
           a.monto_eq_total
      FROM public.fdi_dat_compra_aporte a
     WHERE a.estado = 'aportado'::text AND a.monto_eq_total > 0::numeric
    UNION ALL
    SELECT 'cuenta'::text AS via,
           p.id,
           NULL::bigint,
           p.id,
           p.id_compra,
           p.id_tienda,
           cu.id_inversor,
           p.moneda,
           p.tasa_a_total,
           p.monto_eq_total
      FROM public.fdi_dat_compra_pago p
      JOIN public.fdi_dat_cuenta cu ON cu.id = p.id_cuenta AND cu.id_tienda = p.id_tienda
     WHERE p.origen = 'fondo'::text AND p.monto_eq_total > 0::numeric
), totales AS (
    SELECT f.id_compra, sum(f.monto_eq_total) AS suma_fuentes
      FROM fuentes f
     GROUP BY f.id_compra
), lineas_base AS (
    SELECT l.id AS id_compra_linea, l.id_compra, l.id_tienda, l.id_producto,
           l.cantidad, l.costo_linea, NULLIF(btrim(l.isotanque), ''::text) AS isotanque,
           c.total_financiado, c.moneda_total, c.modo_liquidacion
      FROM public.fdi_dat_compra_linea l
      JOIN public.fdi_dat_compra c ON c.id = l.id_compra
     WHERE c.total_financiado > 0::numeric AND l.cantidad > 0::numeric AND l.costo_linea > 0::numeric
), ajustes AS (
    SELECT a.id_compra,
           COALESCE(sum(a.monto_capitalizado) FILTER (WHERE a.reparto = 'cantidad'), 0) AS aj_cantidad,
           COALESCE(sum(a.monto_capitalizado) FILTER (WHERE a.reparto <> 'cantidad'), 0) AS aj_valor
      FROM public.fdi_dat_compra_ajuste a
     WHERE a.origen_pago = 'fondo' AND a.monto_capitalizado > 0
     GROUP BY a.id_compra
), tot_lineas AS (
    SELECT lb.id_compra, sum(lb.cantidad) AS suma_cantidad, sum(lb.costo_linea) AS suma_costo
      FROM lineas_base lb GROUP BY lb.id_compra
), lineas AS (
    SELECT lb.*,
           lb.costo_linea
             + COALESCE(aj.aj_cantidad, 0) * lb.cantidad / NULLIF(tl.suma_cantidad, 0)
             + COALESCE(aj.aj_valor, 0) * lb.costo_linea / NULLIF(tl.suma_costo, 0) AS peso
      FROM lineas_base lb
      JOIN tot_lineas tl ON tl.id_compra = lb.id_compra
      LEFT JOIN ajustes aj ON aj.id_compra = lb.id_compra
), lineas_peso AS (
    SELECT l.*, sum(l.peso) OVER (PARTITION BY l.id_compra) AS suma_pesos
      FROM lineas l
), pares AS (
    SELECT f.via, f.id_fuente, f.id_aporte, f.id_pago, f.id_compra, f.id_tienda,
           f.id_inversor, f.moneda, f.tasa_a_total, f.monto_eq_total,
           l.id_compra_linea, l.id_producto, l.cantidad, l.costo_linea, l.isotanque,
           l.total_financiado, l.moneda_total, l.modo_liquidacion, t.suma_fuentes,
           l.peso, l.suma_pesos,
           round(f.monto_eq_total * l.peso / l.suma_pesos, 2) AS base
      FROM fuentes f
      JOIN lineas_peso l ON l.id_compra = f.id_compra AND l.id_tienda = f.id_tienda
      JOIN totales t ON t.id_compra = f.id_compra
), marcados AS (
    SELECT p.*,
           row_number() OVER (PARTITION BY p.id_compra_linea ORDER BY p.monto_eq_total DESC, p.via, p.id_fuente) AS rn,
           sum(p.base) OVER (PARTITION BY p.id_compra_linea) AS suma_bases,
           round(p.peso * p.suma_fuentes / p.suma_pesos, 2) AS objetivo
      FROM pares p
)
SELECT m.id_tienda, m.id_compra, m.id_compra_linea, m.id_producto, m.isotanque,
       m.modo_liquidacion, m.moneda_total, m.via, m.id_aporte, m.id_pago, m.id_inversor,
       m.moneda, m.tasa_a_total, m.monto_eq_total, m.costo_linea,
       m.cantidad AS cantidad_linea, m.rn = 1 AS es_aporte_mayor,
       CASE WHEN m.rn = 1 THEN round(m.objetivo - m.suma_bases, 2) ELSE 0::numeric END AS remanente_centavos,
       rep.reparto[m.rn] AS aporte_linea,
       rep.reparto[m.rn] / m.cantidad AS aporte_unidad
  FROM marcados m
  JOIN LATERAL (
      SELECT public.fn_fdi_aplicar_remanente((
                 SELECT array_agg(b.base ORDER BY b.rn)
                   FROM marcados b
                  WHERE b.id_compra_linea = m.id_compra_linea), m.objetivo, 1) AS reparto
  ) rep ON true;

COMMIT;
