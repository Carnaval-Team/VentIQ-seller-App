-- ============================================================================
-- fix_cadena_presentaciones_base_subunidad.sql
-- ============================================================================
-- ⛔ NO APLICAR. SUPERADO.
--
--   Este script movía `es_base` a la unidad más pequeña en los productos
--   afectados. Se descartó porque el arreglo correcto es del motor, no de los
--   datos: ver `supabase/migrations/20261210110000_cadena_base_no_ultima.sql`,
--   que hace que la base pueda estar en cualquier posición de la cadena.
--
--   Se conserva solo como referencia y como plan B (por si algún producto tiene
--   una cadena que el motor siga rechazando por otro motivo). Si se aplicara,
--   el inventario de esos productos pasaría a leerse en gramos.
--
--   Verificación del arreglo real: `sql_updates/verificar_cadena_base_no_ultima.sql`.
-- ============================================================================
-- ----------------------------------------------------------------------------
-- HISTÓRICO (el análisis que llevó al arreglo del motor)
-- ----------------------------------------------------------------------------
-- SÍNTOMA (tienda 200, 2026-12-10):
--   Al cobrar «Plato de spaguetti» la venta falla con
--     INVALID_PRESENTATION_CHAIN
--     «La cadena de presentaciones del producto 12748 no es consumible: factores
--      positivos, estrictamente decrecientes, unicos, con la base (factor_rel = 1)
--      en el ultimo nivel»
--   Lo mismo afecta a «Pan con jamon» (jamón 12724) y «Pan con mayonesa»
--   (mayonesa 12746): los tres platos están bloqueados.
--
-- CAUSA
--   El motor de la venta v2 (`fn_ingrediente_base_alcanzable` y
--   `fn_planificar_entrega_fisica_v2`) exige que la CADENA termine en la
--   presentación base con factor_rel = 1, es decir: **la base tiene que ser la
--   unidad más pequeña** y los empaques se van abriendo hasta ella.
--
--   En estos productos está al revés: la base es el empaque («Unidad», cantidad 1)
--   y el gramo se cargó como sub-unidad (cantidad 0.002). `fn_presentaciones_producto`
--   devuelve entonces [Unidad 1.000 (base), Gramo 0.002] — decreciente, pero
--   terminando en 0.002 y con la base en el primer nivel. Los dos validadores lo
--   rechazan y la venta no llega a descontar nada.
--
--   No es un defecto del descuento de recetas: `fn_cantidad_en_base` convierte
--   bien. Es la validación de la cadena, que es anterior a este trabajo.
--
-- POR QUÉ SE ARREGLA CON DATOS Y NO CON CÓDIGO
--   Relajar los dos validadores obliga a tocar también el planificador de entrega
--   física (lo usan recepciones y transferencias), que asume la misma jerarquía.
--   Es un proyecto, no un parche. En cambio, mover `es_base` a la unidad más
--   pequeña deja la cadena válida sin tocar código:
--
--     antes:  Unidad 1.000 [BASE]  ·  Gramo 0.002      -> inválida
--     después: Unidad 500.000      ·  Gramo 1.000 [BASE] -> válida
--
--   `factor_rel` se calcula como `cantidad / cantidad_de_la_base`
--   (`fn_presentaciones_producto`), así que basta cambiar `es_base`: los factores
--   se recalculan solos y la cadena queda decreciente y terminando en 1.
--
--   El trigger `trg_congelar_factor_presentacion` NO se dispara: congela
--   `cantidad`, `id_presentacion` e `id_producto`, no `es_base`.
--
-- QUÉ CAMBIA EN PANTALLA
--   El stock de esos cinco ingredientes pasa a leerse en la unidad pequeña
--   (gramos), porque la base es la unidad en la que se mide el inventario:
--
--     ingrediente      ahora        después        plato que desbloquea
--     Jamón 12724      50 paquetes  20 000 g       12726 Pan con jamon
--     Queso 12735      50 paquetes  20 000 g       12738
--     Mayonesa 12746   45 paquetes     900 g       12747 Pan con mayonesa
--     Spaghetti 12748  50 paquetes  25 000 g       12750 Plato de spaguetti
--     Puré 12749       80 paquetes  32 000 g       12750 Plato de spaguetti
--
--   Las filas de inventario NO se tocan: siguen en la presentación «Unidad» y se
--   convierten con su factor (×400, ×400, ×20, ×500, ×400). Al recibir se puede
--   seguir eligiendo «Unidad»: el sistema multiplica solo.
--
-- QUÉ NO CAMBIA
--   * Las recetas: siguen apuntando a la presentación «Gramo» y se siguen leyendo
--     «30 g». `fn_cantidad_en_base` devuelve exactamente lo mismo (30 g = 30 base).
--   * La disponibilidad: «Pan con jamon» sigue dando 50 (lo limita el pan).
--   * El descuento: 30 g por unidad vendida, igual que ahora.
--
-- Se omite BEGIN/COMMIT (convención del repo: el runner ya envuelve el archivo).
-- ============================================================================

-- 1) Previsión: qué productos tienen la base en el empaque -----------------------
--    Esperado: los 4 de la tienda 200 (y 2 de la 223). `base_mayor` = true
--    significa «base con la cantidad más grande», el caso que rompe la cadena.
select pp.id_producto, p.denominacion, p.id_tienda,
       (select x.cantidad from public.app_dat_producto_presentacion x
         where x.id_producto = pp.id_producto and x.es_base limit 1) as cantidad_base,
       (select min(x.cantidad) from public.app_dat_producto_presentacion x
         where x.id_producto = pp.id_producto and x.cantidad > 0) as cantidad_minima
  from public.app_dat_producto_presentacion pp
  join public.app_dat_producto p on p.id = pp.id_producto
 where not pp.es_base and pp.cantidad > 0 and pp.cantidad < 1
 order by p.id_tienda, pp.id_producto;

-- 2) CORRECCIÓN: la unidad más pequeña pasa a ser la base ------------------------
--    SOLO tienda 200 (el cliente afectado). La tienda 223 tiene la misma forma en
--    2 productos, pero no está bloqueada: si se le cambia la base, su inventario
--    pasaría a leerse en la unidad pequeña sin que nadie lo haya pedido. Se
--    arregla aparte, con su visto bueno.
--
--    Idempotente: si ya corrió, cada producto queda con una sola base y no cambia
--    nada.
with objetivo as (
    select distinct pp.id_producto
      from public.app_dat_producto_presentacion pp
      join public.app_dat_producto p on p.id = pp.id_producto
     where p.id_tienda = 200
       and not pp.es_base
       and pp.cantidad > 0
       and pp.cantidad < 1
), elegido as (
    select o.id_producto,
           (select x.id
              from public.app_dat_producto_presentacion x
             where x.id_producto = o.id_producto
             order by x.cantidad asc, x.id asc
             limit 1) as id_nueva_base
      from objetivo o
)
update public.app_dat_producto_presentacion pp
   set es_base = (pp.id = e.id_nueva_base)
  from elegido e
 where pp.id_producto = e.id_producto;

-- 3) Verificación: cadena y conversión -----------------------------------------
--    Esperado en cada producto: nivel 1 = empaque con factor > 1 y
--    nivel 2 = base con factor_rel = 1.
select p.id, p.denominacion, f.nivel, f.nombre, f.factor_rel, f.es_base
  from public.app_dat_producto p
  cross join lateral public.fn_presentaciones_producto(p.id) f
 where p.id in (12724, 12735, 12746, 12748, 12749)
 order by p.id, f.nivel;

-- 4) Verificación: el validador de la venta acepta la cadena --------------------
--    Es la función que devolvió INVALID_PRESENTATION_CHAIN. Esperado:
--    status = success. Requiere rol authenticated (no lo puede correr un rol de
--    solo lectura); si no, saltar y probar la venta directamente.
-- select public.fn_ingrediente_base_alcanzable(12724, 244, 'almacen', 30);
--   -> esperado: {"status":"success", ... "presentacion_base":"Gramo" ...}
--
-- 5) Verificación final (la de verdad): cobrar «Pan con jamon», «Pan con
--    mayonesa» y «Plato de spaguetti». Los tres deben pasar y descontar
--    30 g / 50 g / 50 g y 15 g respectivamente.

-- 6) Rollback -------------------------------------------------------------------
--    Volver a dejar el empaque como base (NO recomendado: bloquea la venta):
--      update public.app_dat_producto_presentacion set es_base = false
--       where id in (12996, 13020, 13023, 13025);
--      update public.app_dat_producto_presentacion set es_base = true
--       where id in (12995, 13019, 13022, 13024);

-- ============================================================================
-- PENDIENTE (no es este script)
--   El Admin sigue permitiendo crear un producto con el empaque como base y el
--   gramo como sub-unidad, que es lo que produce esta cadena inválida. Hay que
--   impedirlo en el alta (o forzar que la base sea la unidad de menor cantidad)
--   antes de que otro cliente lo repita.
-- ============================================================================