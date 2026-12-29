-- ============================================================================
-- Solo lectura. Correr en main ANTES de la reparación.
-- La columna del ajuste (id_inversor) llega con el script 24; esta consulta
-- no la usa. El nombre de la tienda está en denominacion.
-- Las columnas que pueden faltar se leen con to_jsonb, para que el archivo
-- corra aunque 01_cuentas o 07 todavía no estén aplicados.
-- ============================================================================

-- 0) Entorno: main tiene del orden de 154 tiendas; newa, unas 14.
SELECT count(*) AS tiendas FROM public.app_dat_tienda;

-- 0b) Columnas de las que depende la lectura.
SELECT table_name, column_name
  FROM information_schema.columns
 WHERE table_schema = 'public'
   AND (
        (table_name = 'app_dat_tienda' AND column_name IN ('denominacion', 'nombre'))
     OR (table_name = 'fdi_dat_cuenta' AND column_name IN ('id_inversor', 'id_concepto', 'nombre'))
     OR (table_name = 'fdi_dat_compra' AND column_name IN ('modo_liquidacion', 'numero_compra'))
     OR (table_name = 'fdi_dat_compra_pago' AND column_name IN ('id_ajuste', 'id_aporte', 'id_cuenta', 'origen'))
     OR (table_name = 'fdi_dat_compra_ajuste' AND column_name IN ('id_inversor', 'monto_capitalizado', 'estado'))
     OR (table_name = 'fdi_dat_inversor' AND column_name IN ('nombre', 'activo'))
   )
 ORDER BY table_name, column_name;

SELECT to_regclass('public.fdi_dat_compra_aporte') IS NOT NULL AS hay_aportes,
       to_regclass('public.fdi_dat_compra_ajuste_fuente') IS NOT NULL AS hay_fuentes_ajuste;

-- 1) Inversores Jorge y Dayan, por tienda.
SELECT i.id_tienda,
       t.denominacion AS tienda,
       i.id AS id_inversor,
       i.nombre,
       i.activo
  FROM public.fdi_dat_inversor i
  JOIN public.app_dat_tienda t ON t.id = i.id_tienda
 WHERE i.nombre ILIKE '%jorge%'
    OR i.nombre ILIKE '%dayan%'
    OR i.nombre ILIKE '%dayán%'
 ORDER BY i.id_tienda, i.nombre;

-- 2) Pagos ligados a un costo posterior. Muestra la cuenta y, si la cuenta
--    ya cuelga de un inversor, quién es. inversor_cuenta vacío = el pago
--    no nombra a nadie por esa vía.
SELECT c.id_tienda,
       t.denominacion AS tienda,
       c.id AS id_compra,
       c.numero_compra,
       c.estado,
       to_jsonb(c)->>'modo_liquidacion' AS modo_liquidacion,
       c.moneda_total,
       a.id AS id_ajuste,
       a.estado AS estado_ajuste,
       a.monto_capitalizado,
       p.id AS id_pago,
       p.origen,
       p.monto,
       p.monto_eq_total,
       p.id_cuenta,
       cu.nombre AS cuenta,
       NULLIF(to_jsonb(cu)->>'id_inversor', '')::bigint AS inversor_cuenta,
       inv.nombre AS nombre_inversor_cuenta,
       NULLIF(to_jsonb(cu)->>'id_concepto', '')::bigint AS concepto_cuenta,
       NULLIF(to_jsonb(p)->>'id_aporte', '')::bigint AS id_aporte,
       p.id_movimiento
  FROM public.fdi_dat_compra_pago p
  JOIN public.fdi_dat_compra c ON c.id = p.id_compra
  JOIN public.app_dat_tienda t ON t.id = c.id_tienda
  LEFT JOIN public.fdi_dat_compra_ajuste a ON a.id = p.id_ajuste
  LEFT JOIN public.fdi_dat_cuenta cu ON cu.id = p.id_cuenta
  LEFT JOIN public.fdi_dat_inversor inv
    ON inv.id = NULLIF(to_jsonb(cu)->>'id_inversor', '')::bigint
   AND inv.id_tienda = cu.id_tienda
 WHERE p.id_ajuste IS NOT NULL
 ORDER BY c.id_tienda, c.numero_compra, p.id;

-- 3) Costos posteriores sin pago que nombre cuenta ni aporte.
SELECT c.id_tienda,
       t.denominacion AS tienda,
       c.id AS id_compra,
       c.numero_compra,
       to_jsonb(c)->>'modo_liquidacion' AS modo_liquidacion,
       a.id AS id_ajuste,
       a.estado,
       a.monto_capitalizado,
       a.created_at
  FROM public.fdi_dat_compra_ajuste a
  JOIN public.fdi_dat_compra c ON c.id = a.id_compra
  JOIN public.app_dat_tienda t ON t.id = c.id_tienda
 WHERE a.estado IN ('por_financiar', 'financiado')
   AND NOT EXISTS (
        SELECT 1 FROM public.fdi_dat_compra_pago p
         WHERE p.id_ajuste = a.id
           AND (
                p.id_cuenta IS NOT NULL
                OR NULLIF(to_jsonb(p)->>'id_aporte', '') IS NOT NULL
           )
   )
 ORDER BY c.id_tienda, c.numero_compra, a.id;

-- 4) Aportes de las compras que tienen pago posterior.
--    Si hay_aportes salió false, omita este bloque.
SELECT c.id AS id_compra,
       c.numero_compra,
       i.nombre AS inversor,
       a.monto_eq_total,
       a.estado,
       a.created_at
  FROM public.fdi_dat_compra_aporte a
  JOIN public.fdi_dat_compra c ON c.id = a.id_compra
  JOIN public.fdi_dat_inversor i ON i.id = a.id_inversor AND i.id_tienda = a.id_tienda
 WHERE c.id IN (
        SELECT DISTINCT p.id_compra
          FROM public.fdi_dat_compra_pago p
         WHERE p.id_ajuste IS NOT NULL
 )
 ORDER BY c.numero_compra, i.nombre, a.id;
