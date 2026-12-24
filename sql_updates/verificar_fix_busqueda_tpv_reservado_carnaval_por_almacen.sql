-- ============================================================================
-- verificar_fix_busqueda_tpv_reservado_carnaval_por_almacen.sql
-- Solo lectura. Despues de aplicar el fix en newa/main.
-- ============================================================================

-- 1) Las dos RPC de la busqueda deben tener el join acotado al almacen del TPV,
--    conservar search_path/atributos y no haberse abierto a anon/PUBLIC.
select p.oid,
       p.proname,
       position('la_carnaval.id_almacen = v_id_almacen' in p.prosrc) > 0 as parcheado,
       position('JOIN carnavalapp."Carrito" cart ON cart.product_id = rpc.id_producto_carnaval' in p.prosrc) > 0 as conserva_ancla,
       p.prosecdef as security_definer,
       p.provolatile,
       p.proconfig,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_execute,
       has_function_privilege('anon', p.oid, 'EXECUTE') as anon_execute,
       has_function_privilege('service_role', p.oid, 'EXECUTE') as service_role_execute
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('get_productos_by_categoria_tpv_search_meta_v4',
                     'get_productos_by_categoria_tpv_search_meta_v3')
 order by p.proname;

-- Esperado:
--   parcheado = true (2 filas), conserva_ancla = true,
--   authenticated_execute = true, service_role_execute = true.
--   v3 conserva search_path="" y v4 search_path=pg_catalog, public.
--   En main anon_execute = false en las dos. En newa la v3 sigue con
--   anon_execute = true por su ACL previa: este parche no toca permisos.

-- 2) Comprobacion funcional (solo lectura) del alcance de la reserva para un
--    TPV concreto: cambiar los dos valores de `params` (por defecto, el caso
--    reportado en produccion: tienda 177 / TPV 249 "CAJA Capiro").
--    Antes: reservado_global sumaba carritos de cualquier ubicacion.
--    Despues: solo cuenta los carritos de ubicaciones del almacen del TPV.
with params as (
    select 177::bigint as id_tienda, 249::bigint as id_tpv
),
v as (
    select t.id_almacen
      from public.app_dat_tpv t
      join params pr on pr.id_tpv = t.id and pr.id_tienda = t.id_tienda
),
st as (
    select distinct on (ip.id_producto,
                        coalesce(ip.id_variante, 0),
                        coalesce(ip.id_opcion_variante, 0),
                        coalesce(ip.id_presentacion, 0),
                        coalesce(ip.id_ubicacion, 0))
           ip.id_producto,
           ip.id_ubicacion,
           ip.cantidad_final
      from public.app_dat_inventario_productos ip
      join public.app_dat_layout_almacen la on la.id = ip.id_ubicacion
      join v on v.id_almacen = la.id_almacen
     order by ip.id_producto,
              coalesce(ip.id_variante, 0),
              coalesce(ip.id_opcion_variante, 0),
              coalesce(ip.id_presentacion, 0),
              coalesce(ip.id_ubicacion, 0),
              ip.id desc
),
stock as (
    select id_producto, sum(cantidad_final) as stock
      from st
     where cantidad_final > 0
     group by id_producto
),
res_global as (
    select rpc.id_producto, sum(c.quantity) as reservado_global
      from public.relation_products_carnaval rpc
      join carnavalapp."Carrito" c on c.product_id = rpc.id_producto_carnaval
     group by rpc.id_producto
),
res_nueva as (
    select rpc.id_producto, sum(c.quantity) as reservado_almacen
      from public.relation_products_carnaval rpc
      join carnavalapp."Carrito" c on c.product_id = rpc.id_producto_carnaval
      join public.app_dat_layout_almacen la on la.id = rpc.id_ubicacion
      join v on v.id_almacen = la.id_almacen
     group by rpc.id_producto
)
select s.id_producto,
       p.denominacion,
       s.stock,
       coalesce(rg.reservado_global, 0) as reservado_global_antes,
       coalesce(rn.reservado_almacen, 0) as reservado_almacen_ahora
  from stock s
  join public.app_dat_producto p on p.id = s.id_producto
  left join res_global rg on rg.id_producto = s.id_producto
  left join res_nueva rn on rn.id_producto = s.id_producto
 where coalesce(rg.reservado_global, 0) <> coalesce(rn.reservado_almacen, 0)
 order by s.id_producto;
