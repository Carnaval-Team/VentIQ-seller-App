-- Verificación del dashboard «Resumen» de Fondo de Inversión.
--
-- SOLO LECTURA: no crea, no modifica y no escribe datos. Se ejecuta antes de
-- publicar el cliente que monta el tab «Resumen» de `/fondo-inversion`, tanto
-- en newa como en el pase a producción.
--
-- Una fila por RPC esperada. `firma_ok = false` (o `existe = false`) significa
-- que el resumen fallaría al cargar: falta desplegar/actualizar el módulo FDI
-- en ese entorno. El dashboard no crea SQL propio; solo consume estas firmas.
--
-- Consumidores en el cliente:
--   fn_fdi_reporte_caja          → KPI «Disponible del fondo» y dona de saldos
--   fn_fdi_reporte_compras       → gráfico «Facturado vs pagado»
--   fn_fdi_reporte_movimientos   → gráfico «Flujo neto del período»
--   fn_fdi_pendientes_panel      → KPI «Pendiente de recibir» y tabla
--   fn_fdi_facturas              → KPI «Facturas por recibir»
--   fn_fdi_saldos                → saldos por cuenta de la pantalla
--   fn_fdi_liquidaciones         → KPI «Ganancia del período»
--   fn_fdi_movimientos           → pestañas de movimientos de la pantalla

with esperado(proname, args) as (values
  ('fn_fdi_reporte_caja',
   'p_id_tienda bigint'),
  ('fn_fdi_reporte_compras',
   'p_id_tienda bigint, p_desde date, p_hasta date'),
  ('fn_fdi_reporte_movimientos',
   'p_id_tienda bigint, p_desde date, p_hasta date'),
  ('fn_fdi_pendientes_panel',
   'p_id_tienda bigint, p_orden text'),
  ('fn_fdi_facturas',
   'p_id_tienda bigint, p_desde date, p_hasta date'),
  ('fn_fdi_saldos',
   'p_id_tienda bigint'),
  ('fn_fdi_liquidaciones',
   'p_id_tienda bigint, p_desde date, p_hasta date'),
  ('fn_fdi_movimientos',
   'p_id_tienda bigint, p_desde date, p_hasta date, p_id_concepto bigint, p_id_cuenta bigint, p_id_medio_pago smallint, p_moneda text, p_tipo character varying, p_limite integer')
)
select e.proname                                                     as rpc,
       (p.oid is not null)                                           as existe,
       coalesce(pg_get_function_identity_arguments(p.oid) = e.args,
                false)                                               as firma_ok,
       pg_get_function_identity_arguments(p.oid)                     as firma_desplegada
from esperado e
left join pg_proc p
       on p.proname = e.proname
      and p.pronamespace = 'public'::regnamespace
order by e.proname;

-- Chequeo en una línea (true = todo listo para publicar el cliente):
--
-- with esperado(proname, args) as (values ...)  -- repetir el bloque de arriba
-- select bool_and(coalesce(pg_get_function_identity_arguments(p.oid) = e.args, false)) as listo
-- from esperado e left join pg_proc p on p.proname = e.proname
--   and p.pronamespace = 'public'::regnamespace;
