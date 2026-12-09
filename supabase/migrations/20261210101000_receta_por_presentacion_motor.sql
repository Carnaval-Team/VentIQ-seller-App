-- ============================================================================
-- 20261210101000 · Receta por presentación (2/3): el motor recursivo
-- ============================================================================
--
-- Qué cambia
--   Las dos recursiones de receta convierten la cantidad del ingrediente a
--   unidades base antes de multiplicar:
--
--     pi.cantidad_necesaria
--       -> public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)
--
--   Nada más cambia: mismas firmas, mismas columnas de salida, mismo filtrado de
--   hojas, mismo `SET search_path`, misma volatilidad
--   (`fn_obtener_ingredientes_recursivos` sigue VOLATILE y
--   `fn_ingredientes_con_parada_tanda` sigue STABLE: la volatilidad de una
--   función NO se conserva con `create or replace`, hay que respetarla).
--
-- Por qué estas dos y no todas
--   `fn_cantidad_en_base(p_id_presentacion, p_cantidad)` devuelve `p_cantidad`
--   intacta cuando la presentación es NULL, así que con la columna recién
--   creada y vacía el resultado es **idéntico al actual**. Eso es lo que
--   permite aplicarlo en caliente y verificarlo con una diferencia simétrica
--   contra `fn_obtener_ingredientes_recursivos_legacy` (debe dar 0 filas).
--
--   Son la raíz de casi todo: `fn_disponibilidad_plato` (lo que ve el TPV),
--   `fn_validar_ingredientes_elaborado(_v2)` (venta), `fn_ingredientes_elaborado_base`
--   (equivalente base), `fn_descontar/devolver_ingredientes_elaborado(_v2)`,
--   `fn_eliminar_producto_orden` y `fn_productos_cocina_tpv`.
--
--   `fn_ingredientes_con_parada_tanda` es una copia paralela de la misma
--   recursión (con parada en `por_tanda`); va en la misma migración para que no
--   queden dos motores midiendo distinto. La usan `fn_producir_tanda`,
--   `fn_anular_tanda` y `fn_platos_por_tanda_cocina`.
--
-- Qué NO entra aquí (fases 2 y 3 del plan)
--   * Devoluciones de estado de operación y `fn_costo_ingredientes_producto`.
--   * Reportes de consumo.
--   * `unidad_medida`: sigue siendo informativa. `NULL`, 'und' y 'un' significan
--     unidades base y no se interpretan como presentación.
--
-- Rollback: recrear ambas funciones con el cuerpo de
-- `fn_obtener_ingredientes_recursivos_legacy` (para la primera) y sin la
-- conversión (para la segunda). La columna puede quedarse: sobra si está NULL.
-- ============================================================================

-- 1. Motor recursivo principal ---------------------------------------------------
create or replace function public.fn_obtener_ingredientes_recursivos(
  p_id_producto_elaborado bigint,
  p_cantidad_producto     numeric default 1
)
returns table (
  id_ingrediente           bigint,
  cantidad_total_necesaria numeric,
  nivel_recursion          integer
)
language plpgsql
set search_path to 'public', 'pg_catalog'
as $function$
begin
  return query
  with recursive ingredientes_recursivos as (
    -- Caso base: ingredientes directos del producto.
    -- (fase 1) cantidad en la presentación de la receta -> unidades base.
    select
      pi.id_ingrediente,
      public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)
        * p_cantidad_producto as cantidad_total,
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
      public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)
        * ir.cantidad_total as cantidad_total,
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

comment on function public.fn_obtener_ingredientes_recursivos(bigint, numeric) is
  'Receta de un elaborado explotada a hojas físicas. La cantidad de cada línea se convierte a unidades base según id_presentacion (fn_cantidad_en_base); NULL = unidades base.';

-- 2. Motor con parada en por_tanda ------------------------------------------------
-- `default 1` es OBLIGATORIO en los dos: `create or replace function` no puede
-- quitar un default existente y falla con
-- "42P13 cannot remove parameter defaults from existing function".
create or replace function public.fn_ingredientes_con_parada_tanda(
  p_id_producto_elaborado bigint,
  p_cantidad_producto     numeric default 1
)
returns table (
  id_ingrediente           bigint,
  cantidad_total_necesaria numeric,
  nivel_recursion          integer,
  es_por_tanda             boolean
)
language plpgsql
stable
set search_path to 'public', 'pg_catalog'
as $function$
begin
  return query
  with recursive ingredientes as (
    -- (fase 1) cantidad en la presentación de la receta -> unidades base.
    select
      pi.id_ingrediente,
      public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)
        * p_cantidad_producto as cantidad_total,
      1 as nivel,
      array[p_id_producto_elaborado] as ruta
    from app_dat_producto_ingredientes pi
    where pi.id_producto_elaborado = p_id_producto_elaborado

    union all

    -- Se BAJA por hijos elaborados que NO sean por_tanda, y por servicios
    -- (si el servicio no tiene receta no produce hijos y queda excluido
    -- como hoja: su stock es simbolico).
    select
      pi.id_ingrediente,
      public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)
        * ing.cantidad_total as cantidad_total,
      ing.nivel + 1 as nivel,
      ing.ruta || pi.id_producto_elaborado as ruta
    from app_dat_producto_ingredientes pi
    inner join ingredientes ing on pi.id_producto_elaborado = ing.id_ingrediente
    inner join app_dat_producto p on p.id = pi.id_producto_elaborado
    where (
        (p.es_elaborado = true
          and coalesce(p.modo_elaboracion, 'al_pedido') <> 'por_tanda')
        or p.es_servicio = true
      )
      and not (pi.id_producto_elaborado = any(ing.ruta))
      and ing.nivel < 10
  )
  select
    ing.id_ingrediente,
    sum(ing.cantidad_total)::numeric as cantidad_total_necesaria,
    max(ing.nivel)::integer          as nivel_recursion,
    bool_or(p.es_elaborado = true
            and coalesce(p.modo_elaboracion, 'al_pedido') = 'por_tanda') as es_por_tanda
  from ingredientes ing
  inner join app_dat_producto p on p.id = ing.id_ingrediente
  where (p.es_elaborado = false and p.es_servicio = false)
     or coalesce(p.modo_elaboracion, 'al_pedido') = 'por_tanda'
  group by ing.id_ingrediente;
end;
$function$;

comment on function public.fn_ingredientes_con_parada_tanda(bigint, numeric) is
  'Igual que fn_obtener_ingredientes_recursivos pero se detiene en los hijos por_tanda (se venden hechos). Convierte cada línea a unidades base según id_presentacion.';