-- Fase 4 (preparación) — `fn_top_utilidad_productos` y
-- `fn_productos_utilidad_negativa` no se podían ejecutar.
--
-- Error 42703: filtraban por `vpu.tienda_id` / `vpu.categoria_id`, columnas que
-- no existen en `vw_producto_utilidad_bruta`; la vista expone los NOMBRES
-- (`tienda`, `categoria`). Se resuelven los ids por join contra
-- `app_dat_tienda.denominacion` y `app_dat_categoria.denominacion`.
--
-- Sin cambios de tabla ni datos.

create or replace function public.fn_top_utilidad_productos(
    p_limit integer default 10,
    p_tienda_id bigint default null,
    p_categoria_id bigint default null
)
returns table(
    producto_id bigint,
    producto_nombre character varying,
    sku character varying,
    categoria character varying,
    tienda character varying,
    costo_promedio_usd numeric,
    costo_promedio_cup numeric,
    precio_venta_cup numeric,
    utilidad_bruta_cup numeric,
    margen_bruto_porcentual numeric,
    posicion_ranking bigint
)
language plpgsql
as $function$
begin
    return query
    select vpu.producto_id,
           vpu.producto,
           vpu.sku,
           vpu.categoria,
           vpu.tienda,
           vpu.costo_promedio_usd,
           vpu.costo_promedio_cup,
           vpu.precio_venta_cup,
           vpu.utilidad_bruta_cup,
           vpu.margen_bruto_porcentual,
           row_number() over (order by vpu.utilidad_bruta_cup desc) as posicion_ranking
    from vw_producto_utilidad_bruta vpu
    join app_dat_tienda t on t.denominacion = vpu.tienda
    left join app_dat_categoria c on c.denominacion = vpu.categoria
    where (p_tienda_id is null or t.id = p_tienda_id)
      and (p_categoria_id is null or c.id = p_categoria_id)
      and vpu.utilidad_bruta_cup is not null
    order by vpu.utilidad_bruta_cup desc
    limit p_limit;
end;
$function$;

create or replace function public.fn_productos_utilidad_negativa(
    p_limit integer default 10,
    p_tienda_id bigint default null,
    p_categoria_id bigint default null
)
returns table(
    producto_id bigint,
    producto_nombre character varying,
    sku character varying,
    categoria character varying,
    tienda character varying,
    costo_promedio_usd numeric,
    costo_promedio_cup numeric,
    precio_venta_cup numeric,
    utilidad_bruta_cup numeric,
    margen_bruto_porcentual numeric,
    perdida_total numeric,
    posicion_ranking bigint
)
language plpgsql
as $function$
begin
    return query
    select vpu.producto_id,
           vpu.producto,
           vpu.sku,
           vpu.categoria,
           vpu.tienda,
           vpu.costo_promedio_usd,
           vpu.costo_promedio_cup,
           vpu.precio_venta_cup,
           vpu.utilidad_bruta_cup,
           vpu.margen_bruto_porcentual,
           abs(vpu.utilidad_bruta_cup) as perdida_total,
           row_number() over (order by vpu.utilidad_bruta_cup asc) as posicion_ranking
    from vw_producto_utilidad_bruta vpu
    join app_dat_tienda t on t.denominacion = vpu.tienda
    left join app_dat_categoria c on c.denominacion = vpu.categoria
    where vpu.utilidad_bruta_cup < 0
      and (p_tienda_id is null or t.id = p_tienda_id)
      and (p_categoria_id is null or c.id = p_categoria_id)
    order by vpu.utilidad_bruta_cup asc
    limit p_limit;
end;
$function$;
