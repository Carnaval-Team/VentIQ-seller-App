-- ============================================================================
-- 20261210100000 · Receta por presentación (1/3): la columna
-- ============================================================================
--
-- Contexto
--   `app_dat_producto_ingredientes.cantidad_necesaria` se interpreta SIEMPRE en
--   la presentación BASE del ingrediente: el motor recursivo la multiplica tal
--   cual y la compara contra `fn_stock_producto_almacen`, que devuelve unidades
--   base. La columna `unidad_medida` (texto) es informativa y NO entra en el
--   cálculo.
--
--   Caso real (tienda 200, producto 12726 «Pan con jamon»): la receta guarda
--   «30» de jamón porque el usuario quiso escribir 30 GRAMOS. El jamón tiene
--   presentación base «Unidad» (1 unidad = 400 g) y una presentación «Gramo»
--   con factor 0.0025. El motor lee 30 unidades ≈ 12 kg por pan, así que con 50
--   unidades en stock solo deja preparar 1.
--
-- Por qué una FK y no la columna de texto
--   `unidad_medida` tiene cuatro formatos en producción (NULL 537, 'und' 512,
--   'un' 4, 'g' 5). Resolver por nombre obligaría a comparar cadenas, un
--   renombrado del nomenclador rompería recetas, y 'und' sobre un ingrediente
--   con base «Gramo» (74 filas hoy) se multiplicaría ×400. La FK apunta a
--   `app_dat_producto_presentacion.id`, que ya es por producto y cuyo factor
--   relativo ya calcula `fn_presentaciones_producto().factor_rel`.
--
-- Alcance / seguridad
--   * ADD COLUMN nullable, FK, índice parcial, trigger de validación y una copia
--     de verificación. No altera columnas existentes ni firmas en uso.
--   * Ninguna fila queda con valor: `id_presentacion` nace NULL y
--     `fn_cantidad_en_base(NULL, x) = x` (verificado en producción), así que el
--     comportamiento de TODAS las recetas actuales es idéntico hasta que el
--     Admin escriba la columna. Ese es el argumento de despliegue de las fases
--     1–3 del plan `docs/planes/recetas/receta-por-presentacion.md`.
--   * `fn_cantidad_en_base` ya tiene EXECUTE para PUBLIC/anon/authenticated
--     (verificado en `proacl`), así que las cadenas que corren como anon no se
--     rompen al empezar a llamarla desde el motor.
--   * `unidad_medida` NO se toca: queda como texto informativo y para las
--     recetas heredadas, que siguen midiendo en unidades base.
--
-- Verificado antes de escribir (producción, 2026-12-09)
--   * `app_dat_producto_presentacion.id` es PRIMARY KEY -> destino de FK válido.
--   * `fn_cantidad_en_base(12996, 30) = 0.075`, `fn_cantidad_en_base(null, 30) = 30`.
--   * 0 filas con `id_presentacion` (columna nueva) -> el trigger no actúa sobre
--     datos existentes.
--
-- Se omite BEGIN/COMMIT a propósito: el runner ya envuelve el archivo en una
-- transacción y un BEGIN anidado avisa y puede confirmar la de fuera.
-- Convención del repo (ver 20261101120000_add_especial_categoria_tienda.sql).
-- ============================================================================

-- 1. La columna -----------------------------------------------------------------
alter table public.app_dat_producto_ingredientes
  add column if not exists id_presentacion bigint;

comment on column public.app_dat_producto_ingredientes.id_presentacion is
  'Presentación en la que está expresada cantidad_necesaria (app_dat_producto_presentacion.id del ingrediente). NULL = unidades base, igual que las recetas heredadas con unidad_medida NULL/und/un. Se convierte con fn_cantidad_en_base(id_presentacion, cantidad_necesaria).';

-- 2. Integridad referencial -----------------------------------------------------
--    on delete set null: si se borra la presentación, la receta vuelve a medir
--    en unidades base en vez de quedar apuntando a la nada.
alter table public.app_dat_producto_ingredientes
  drop constraint if exists fk_app_dat_producto_ingredientes_presentacion;

alter table public.app_dat_producto_ingredientes
  add constraint fk_app_dat_producto_ingredientes_presentacion
  foreign key (id_presentacion)
  references public.app_dat_producto_presentacion(id)
  on delete set null;

-- 3. Índice parcial: casi todas las filas serán NULL -----------------------------
create index if not exists idx_app_dat_producto_ingredientes_presentacion
  on public.app_dat_producto_ingredientes (id_presentacion)
  where id_presentacion is not null;

-- 4. Red de seguridad: la presentación tiene que ser del ingrediente --------------
--    Sin esto se puede guardar el id de una presentación de OTRO producto y el
--    factor aplicado sería el equivocado, en silencio.
create or replace function public.fn_validar_presentacion_ingrediente()
returns trigger
language plpgsql
set search_path to 'public', 'pg_catalog'
as $function$
begin
  if new.id_presentacion is not null and not exists (
    select 1
      from public.app_dat_producto_presentacion pp
     where pp.id = new.id_presentacion
       and pp.id_producto = new.id_ingrediente
  ) then
    raise exception
      'PRESENTACION_NO_PERTENECE_AL_INGREDIENTE: la presentación % no es del ingrediente % (receta %)',
      new.id_presentacion, new.id_ingrediente, new.id_producto_elaborado
      using errcode = '23514';
  end if;

  return new;
end;
$function$;

comment on function public.fn_validar_presentacion_ingrediente() is
  'Impide guardar en la receta una presentación que no pertenece al ingrediente. Evita aplicar un factor equivocado en silencio.';

drop trigger if exists trg_validar_presentacion_ingrediente
  on public.app_dat_producto_ingredientes;

create trigger trg_validar_presentacion_ingrediente
  before insert or update of id_presentacion, id_ingrediente
  on public.app_dat_producto_ingredientes
  for each row
  execute function public.fn_validar_presentacion_ingrediente();

-- 5. Oráculo de verificación ------------------------------------------------------
--    Copia literal del cuerpo vivo de fn_obtener_ingredientes_recursivos
--    (md5 666fa0e380e4dbadcb8bc0b4f7fda511) para comparar nuevo vs viejo en
--    `sql_updates/verificar_receta_por_presentacion.sql`. Sin EXECUTE para
--    clientes: no es API, es la red de seguridad de la migración.
--
--    Se puede retirar cuando ninguna receta quede sin id_presentacion; hasta
--    entonces no estorba.
create or replace function public.fn_obtener_ingredientes_recursivos_legacy(
  p_id_producto_elaborado bigint,
  p_cantidad_producto     numeric default 1
)
returns table (
  id_ingrediente          bigint,
  cantidad_total_necesaria numeric,
  nivel_recursion         integer
)
language plpgsql
set search_path to 'public', 'pg_catalog'
as $function$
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

comment on function public.fn_obtener_ingredientes_recursivos_legacy(bigint, numeric) is
  'Copia congelada del motor de recetas ANTES de la conversión por presentación. Solo para verificar equivalencia; sin EXECUTE para clientes.';

revoke all on function public.fn_obtener_ingredientes_recursivos_legacy(bigint, numeric)
  from public, anon, authenticated;

-- Nota: el script de verificación NO usa este oráculo para comparar (lo
-- necesitaría el owner y el MCP de administración es read-only). Lleva la
-- fórmula vieja congelada en línea. Esta copia existe para el rollback y como
-- referencia legible de lo que hacía el motor antes de la fase 1.