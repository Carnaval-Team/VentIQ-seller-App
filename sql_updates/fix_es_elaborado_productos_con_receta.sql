-- ============================================================================
-- fix_es_elaborado_productos_con_receta.sql
-- ============================================================================
-- SÍNTOMA (producción, 2026-12-09, tienda 200):
--   «Pan con jamon» (producto 12726) tiene receta (Pan 1 + Jamón 30), pero el
--   TPV solo deja vender 1 unidad y al vender descuenta el SKU del pan con
--   jamón (app_dat_inventario_productos de 12726) en vez de los ingredientes.
--
-- CAUSA:
--   El producto quedó con es_elaborado = false.
--   `insert_producto_completo_v3` (la RPC del alta del Admin) NO incluye
--   `es_elaborado` en su INSERT (tampoco `es_paquete`). El único sitio que lo
--   ponía a true era `ProductService.insertProductIngredients`, y desde el
--   commit 36013a61 ("multimoneda", 2026-11-17) esa función devuelve antes de
--   actualizar cuando la receta se guarda en modo atómico
--   (`guardarAtomico: true`), que es justo lo que hace el alta de producto.
--
--   Con es_elaborado = false:
--     · fn_resolver_origen_venta(12726, <tpv>) devuelve
--       {"origen":"barra","descontar":"sku"}  -> la venta consume el SKU.
--     · El catálogo muestra el stock propio (la unidad artificial que crea
--       crearInventarioInicialProducto) en vez de la disponibilidad calculada
--       con la receta.
--
-- ALCANCE medido (productos con receta que no son servicio ni paquete):
--   tienda 200 -> 12720 «Taza de cafe»      (disponible calculado: 10)
--                 12726 «Pan con jamon»     (disponible calculado:  1)
--   tienda 238 -> 11991 «Coquetas Fritas»          (0: falta Condimentos/Harina)
--                 11997 «Hamb-Nat-Pollo»           (6)
--                 11999 «Hamb-Nat-Cerdo»           (1)
--                 12000 «Hamb-Nat-Res»             (5)
--                 12002 «Pizza Q.Blanco»           (0: falta Harina/Salsa/Cartón)
--                 12003 «Pizza Q.Gouda»            (0)
--                 12004 «Pizza Esp.Blanco»         (0)
--
--   Ojo: los que dan 0 dejarían de venderse hasta que se cargue la materia
--   prima. Es el comportamiento correcto de un elaborado, pero es decisión del
--   cliente. Por eso el UPDATE por defecto solo toca los que hoy sí se pueden
--   preparar (disponible >= 1), y el paso 2-bis permite acotar a una tienda.
--
-- REQUISITO: desplegar el Admin corregido, o el próximo elaborado que se cree
-- volverá a quedar con es_elaborado = false.
--
-- Todo el script es idempotente: se puede volver a correr sin efectos extra.
-- ============================================================================

-- ────────────────────────────────────────────────────────────────────────────
-- 1) PREVISIÓN (solo lectura): qué se va a tocar y cuánto quedaría disponible
-- ────────────────────────────────────────────────────────────────────────────
with objetivo as (
    select p.id, p.id_tienda, p.denominacion
      from public.app_dat_producto p
     where p.deleted_at is null
       and coalesce(p.es_elaborado, false) = false
       and coalesce(p.es_servicio, false) = false
       and coalesce(p.es_paquete, false) = false
       and exists (select 1
                     from public.app_dat_producto_ingredientes pi
                    where pi.id_producto_elaborado = p.id)
), calculo as (
    select o.id, o.id_tienda, o.denominacion,
           min(floor(coalesce(public.fn_stock_producto_almacen(r.id_ingrediente, t.id_almacen), 0)
                     / nullif(r.cantidad_total_necesaria, 0))) as disponible
      from objetivo o
      cross join lateral public.fn_obtener_ingredientes_recursivos(o.id, 1) r
      join public.app_dat_tpv t on t.id_tienda = o.id_tienda
     group by o.id, o.id_tienda, o.denominacion
)
select id, id_tienda, denominacion, disponible,
       case when disponible >= 1 then 'SE CORRIGE' else 'REVISAR (sin materia prima)' end as accion
  from calculo
 order by id_tienda, id;

-- ────────────────────────────────────────────────────────────────────────────
-- 2) REPARACIÓN por defecto: solo elaborados que hoy sí se pueden preparar
--    (toca 12720, 12726 de la tienda 200 y 11997, 11999, 12000 de la 238)
-- ────────────────────────────────────────────────────────────────────────────
update public.app_dat_producto p
   set es_elaborado = true
 where p.deleted_at is null
   and coalesce(p.es_elaborado, false) = false
   and coalesce(p.es_servicio, false) = false
   and coalesce(p.es_paquete, false) = false
   and exists (select 1
                 from public.app_dat_producto_ingredientes pi
                where pi.id_producto_elaborado = p.id)
   and not exists (
        select 1
          from public.fn_obtener_ingredientes_recursivos(p.id, 1) r
          join public.app_dat_tpv t on t.id_tienda = p.id_tienda
         where floor(coalesce(public.fn_stock_producto_almacen(r.id_ingrediente, t.id_almacen), 0)
                     / nullif(r.cantidad_total_necesaria, 0)) < 1
   );

-- 2-bis) Variante acotada a una sola tienda. Si solo quieres la 200, sustituye
--        el UPDATE del paso 2 por este:
-- update public.app_dat_producto
--    set es_elaborado = true
--  where id in (12720, 12726);

-- ────────────────────────────────────────────────────────────────────────────
-- 3) REPARACIÓN completa (descomentar SOLO con el visto bueno del cliente)
--    Marca elaborados también los que hoy dan 0 por falta de materia prima.
--    Dejarán de venderse hasta que se cargue el stock de sus ingredientes.
-- ────────────────────────────────────────────────────────────────────────────
-- update public.app_dat_producto p
--    set es_elaborado = true
--  where p.deleted_at is null
--    and coalesce(p.es_elaborado, false) = false
--    and coalesce(p.es_servicio, false) = false
--    and coalesce(p.es_paquete, false) = false
--    and exists (select 1
--                  from public.app_dat_producto_ingredientes pi
--                 where pi.id_producto_elaborado = p.id);

-- ────────────────────────────────────────────────────────────────────────────
-- 4) VERIFICACIÓN
-- ────────────────────────────────────────────────────────────────────────────
-- 4.a No debe quedar ningún producto con receta sin marcar como elaborado
--     (salvo los de la lista REVISAR del paso 1).
select p.id, p.id_tienda, p.denominacion, p.es_elaborado
  from public.app_dat_producto p
 where p.deleted_at is null
   and coalesce(p.es_elaborado, false) = false
   and coalesce(p.es_servicio, false) = false
   and coalesce(p.es_paquete, false) = false
   and exists (select 1
                 from public.app_dat_producto_ingredientes pi
                where pi.id_producto_elaborado = p.id)
 order by p.id_tienda, p.id;

-- 4.b El enrutamiento ya debe decir 'ingredientes' (no 'sku') para el caso
--     reportado. TPVs de la tienda 200: 186 y 253.
-- select public.fn_resolver_origen_venta(12726, 186);
--   -> esperado: {"origen":"barra","descontar":"ingredientes",...}
--
-- 4.c Disponibilidad que verá el TPV (debe dar 10 para 12720 y 1 para 12726):
-- select p.id, p.denominacion,
--        min(floor(public.fn_stock_producto_almacen(r.id_ingrediente, t.id_almacen)
--                  / nullif(r.cantidad_total_necesaria, 0))) as disponible
--   from public.app_dat_producto p
--   cross join lateral public.fn_obtener_ingredientes_recursivos(p.id, 1) r
--   join public.app_dat_tpv t on t.id_tienda = p.id_tienda
--  where p.id in (12720, 12726)
--  group by p.id, p.denominacion;

-- ============================================================================
-- 5) RECETA DEL JAMÓN — por qué sigue dando 1 y cómo se corrige
-- ============================================================================
-- La receta de 12726 pide `cantidad_necesaria = 30` de jamón (id 12724).
-- El motor de recetas NO usa `unidad_medida` ni la presentación elegida en el
-- Admin: `fn_obtener_ingredientes_recursivos` multiplica `cantidad_necesaria`
-- tal cual y la compara contra el stock en la presentación BASE del
-- ingrediente. Para el Jamón la base es «Unidad» (factor 1) y «Gramo» vale
-- 0.0025 unidades (1 unidad = 400 g). Por eso 30 se interpreta como 30
-- unidades ≈ 12 kg por pan, y con 50 unidades en stock el máximo es 1.
--
-- Si los 30 son GRAMOS, la cantidad equivalente en unidades base es:
--     30 g * 0.0025 = 0.075
-- Con eso, la disponibilidad pasa a estar limitada por el pan (50), no por el
-- jamón (50 / 0.075 = 666).
--
-- 5.a Previsión (solo lectura)
select id, id_ingrediente, cantidad_necesaria, unidad_medida,
       round(cantidad_necesaria * 0.0025, 4) as equivalente_en_unidades_base_30g
  from public.app_dat_producto_ingredientes
 where id_producto_elaborado = 12726 and id_ingrediente = 12724;

-- 5.b Corrección (descomentar tras confirmar que son 30 gramos).
--     Ojo: la receta se verá como 0.075 en el Admin; es la limitación actual
--     del motor, no un error de captura.
-- update public.app_dat_producto_ingredientes
--    set cantidad_necesaria = 0.075
--  where id_producto_elaborado = 12726
--    and id_ingrediente = 12724;