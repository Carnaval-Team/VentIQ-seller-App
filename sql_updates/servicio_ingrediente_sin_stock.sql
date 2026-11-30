-- Servicio como ingrediente de un elaborado/servicio: su stock es simbólico
-- (siempre 1), no un límite. Regla acordada:
--   - Servicio ingrediente CON receta  → se expande hasta las hojas físicas.
--   - Servicio ingrediente SIN receta  → no consume nada (no es hoja).
-- Antes quedaba como hoja y fn_consumir_ingrediente_base_v2 descontaba su
-- inventario simbólico: pedir 2+ de un elaborado que lleva un servicio
-- fallaba con INSUFFICIENT_STOCK_INGREDIENT.
--
-- Ambas funciones conservan firma y columnas; solo cambia la regla de
-- expansión/filtro. Los llamadores (fn_validar_ingredientes_elaborado_v2,
-- fn_descontar_ingredientes_elaborado(_v2), fn_ingredientes_elaborado_base)
-- heredan la regla sin cambios.
--
-- El cliente (ventiq_app) espeja esta regla en
-- lib/utils/elaborado_recipe_expand.dart. Aplicar el SQL antes de publicar
-- la app: si el cliente expande servicios y el servidor no, la venta pasa
-- el chequeo local pero el descuento sigue cobrando el stock simbólico.

CREATE OR REPLACE FUNCTION public.fn_obtener_ingredientes_recursivos(
    p_id_producto_elaborado bigint,
    p_cantidad_producto numeric DEFAULT 1)
 RETURNS TABLE(id_ingrediente bigint, cantidad_total_necesaria numeric, nivel_recursion integer)
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_catalog'
AS $function$
begin
  return query
  with recursive ingredientes_recursivos as (
    -- Caso base: ingredientes directos del producto
    select
      pi.id_ingrediente,
      pi.cantidad_necesaria * p_cantidad_producto as cantidad_total,
      1 as nivel,
      array[p_id_producto_elaborado] as ruta_productos
    from public.app_dat_producto_ingredientes pi
    where pi.id_producto_elaborado = p_id_producto_elaborado

    union all

    -- Caso recursivo: ingredientes que tambien son elaborados o servicios
    -- con receta. Un servicio sin receta no produce hijos y queda excluido
    -- por el filtro de hojas de abajo (no consume su stock simbolico).
    select
      pi.id_ingrediente,
      pi.cantidad_necesaria * ir.cantidad_total as cantidad_total,
      ir.nivel + 1 as nivel,
      ir.ruta_productos || pi.id_producto_elaborado as ruta_productos
    from public.app_dat_producto_ingredientes pi
    inner join ingredientes_recursivos ir on pi.id_producto_elaborado = ir.id_ingrediente
    inner join public.app_dat_producto p on p.id = pi.id_producto_elaborado
    where (p.es_elaborado = true or p.es_servicio = true)
      and not (pi.id_producto_elaborado = any(ir.ruta_productos)) -- evitar ciclos
      and ir.nivel < 10                                            -- limite de seguridad
  )
  -- Agrupar y sumar cantidades de ingredientes duplicados.
  -- Hojas = solo productos fisicos: ni elaborados ni servicios (el servicio
  -- sin receta no consume nada; con receta ya se expandio arriba).
  select
    ir.id_ingrediente,
    sum(ir.cantidad_total) as cantidad_total_necesaria,
    max(ir.nivel) as nivel_recursion
  from ingredientes_recursivos ir
  inner join public.app_dat_producto p on p.id = ir.id_ingrediente
  where p.es_elaborado = false and p.es_servicio = false
  group by ir.id_ingrediente;
end;
$function$;


-- Misma regla en la variante consciente de por_tanda (disponibilidad /
-- "hasta N"): un hijo por_tanda sigue siendo hoja con stock real; un
-- servicio se expande si tiene receta y se omite si no.
CREATE OR REPLACE FUNCTION public.fn_ingredientes_con_parada_tanda(
    p_id_producto_elaborado bigint,
    p_cantidad_producto numeric DEFAULT 1)
 RETURNS TABLE(id_ingrediente bigint, cantidad_total_necesaria numeric, nivel_recursion integer, es_por_tanda boolean)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_catalog'
AS $function$
BEGIN
  RETURN QUERY
  WITH RECURSIVE ingredientes AS (
    SELECT
      pi.id_ingrediente,
      pi.cantidad_necesaria * p_cantidad_producto AS cantidad_total,
      1 AS nivel,
      ARRAY[p_id_producto_elaborado] AS ruta
    FROM app_dat_producto_ingredientes pi
    WHERE pi.id_producto_elaborado = p_id_producto_elaborado

    UNION ALL

    -- Se BAJA por hijos elaborados que NO sean por_tanda, y por servicios
    -- (si el servicio no tiene receta no produce hijos y queda excluido
    -- como hoja: su stock es simbolico).
    SELECT
      pi.id_ingrediente,
      pi.cantidad_necesaria * ing.cantidad_total AS cantidad_total,
      ing.nivel + 1 AS nivel,
      ing.ruta || pi.id_producto_elaborado AS ruta
    FROM app_dat_producto_ingredientes pi
    INNER JOIN ingredientes ing ON pi.id_producto_elaborado = ing.id_ingrediente
    INNER JOIN app_dat_producto p ON p.id = pi.id_producto_elaborado
    WHERE (
        (p.es_elaborado = true
          AND COALESCE(p.modo_elaboracion, 'al_pedido') <> 'por_tanda')
        OR p.es_servicio = true
      )
      AND NOT (pi.id_producto_elaborado = ANY(ing.ruta))
      AND ing.nivel < 10
  )
  SELECT
    ing.id_ingrediente,
    SUM(ing.cantidad_total)::numeric AS cantidad_total_necesaria,
    MAX(ing.nivel)::integer          AS nivel_recursion,
    bool_or(p.es_elaborado = true
            AND COALESCE(p.modo_elaboracion, 'al_pedido') = 'por_tanda') AS es_por_tanda
  FROM ingredientes ing
  INNER JOIN app_dat_producto p ON p.id = ing.id_ingrediente
  WHERE (p.es_elaborado = false AND p.es_servicio = false)
     OR COALESCE(p.modo_elaboracion, 'al_pedido') = 'por_tanda'
  GROUP BY ing.id_ingrediente;
END;
$function$;
