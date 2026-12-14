-- =============================================================================
-- Listas de precios por TPV — Respaldo del módulo viejo (F8, paso previo al DROP)
-- Origen: producción (main), leído en solo lectura el 2026-12-10.
-- Contenido: las 4 filas de public.app_dat_precio_tpv que se perderían al
-- retirar el módulo (D10). NO se migran a listas: se guardan por trazabilidad.
--
-- Para restaurarlas si hiciera falta, ejecutar este archivo en el proyecto que
-- conserva la tabla (antes del DROP). `overriding system value` respeta los id
-- originales aunque la columna sea identity.
-- =============================================================================
begin;

insert into public.app_dat_precio_tpv
    (id, id_producto, id_tpv, precio_venta_cup, fecha_desde, fecha_hasta,
     es_activo, deleted_at, created_at, updated_at, precio_venta_usd)
overriding system value
values
    (4, 1372,  70,  27.00,   date '2025-11-01', null, true, null,
        timestamptz '2025-11-01 00:24:29.412417-04',
        timestamptz '2025-11-01 00:24:29.412417-04', null),
    (5, 9925,  212, 30.00,   date '2026-05-18', null, true, null,
        timestamptz '2026-05-18 23:53:09.898725-04',
        timestamptz '2026-05-18 23:53:39.560918-04', null),
    (6, 11151, 239, 2650.00, date '2026-09-27', null, true, null,
        timestamptz '2026-09-27 07:49:43.466234-04',
        timestamptz '2026-09-27 07:49:43.466234-04', null),
    (7, 11152, 239, 250.00,  date '2026-09-27', null, true, null,
        timestamptz '2026-09-27 07:50:26.835058-04',
        timestamptz '2026-09-27 07:50:26.835058-04', null)
on conflict (id) do nothing;

commit;

-- Notas del respaldo:
-- * tienda 227 (TPV 239, productos 11151 y 11152) es la única que hoy usa el
--   módulo en main. Su configuración NO se migra a listas de precios; hay que
--   avisarle de que la vuelve a configurar con el módulo nuevo (F5b).
-- * Las filas 4 y 5 son de TPV 70 (producto 1372) y TPV 212 (producto 9925).
-- * Ninguna fila tiene precio_venta_usd: el módulo viejo guardaba solo CUP.
