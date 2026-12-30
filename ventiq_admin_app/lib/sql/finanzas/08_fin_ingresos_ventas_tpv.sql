-- ============================================================================
-- Finanzas · Fix HL35: ingresos del estado de resultados desde las ventas
-- ============================================================================
-- En algunas ventas (newa y ~0,3 % de main) `app_dat_operacion_venta.importe_total`
-- es nulo, aunque las líneas (`app_dat_extraccion_productos.importe`) y los pagos
-- sí tienen importe. `_fin_resumen_base` tomaba el ingreso de
-- `fn_analisis_ventas_filtrado` (que suma ese campo nulo) y el costo de ventas
-- de `fn_reporte_ventas_gananciasv5` (que usa las líneas de ventas completadas y
-- pagadas), así que el resultado era ingresos 0 y utilidad negativa.
--
-- El arreglo no toca las ventas ni los pagos: hace que la utilidad bruta,
-- operativa y neta usen el ingreso de la MISMA fuente que el costo de ventas.
-- Se renombra la base anterior y se deja una envoltura con el mismo nombre para
-- que `fn_fin_resumen`, `fn_fin_tendencias` y `fn_fin_flujo_caja` la usen sin
-- cambiar sus llamadas.
-- ============================================================================

do $$
begin
  if to_regprocedure('public._fin_resumen_base_ingresos_ov(bigint,date,date)') is null
     and to_regprocedure('public._fin_resumen_base(bigint,date,date)') is not null then
    alter function public._fin_resumen_base(bigint, date, date)
      rename to _fin_resumen_base_ingresos_ov;
  end if;
end $$;

create or replace function public._fin_resumen_base(
  p_id_tienda bigint,
  p_desde date default null,
  p_hasta date default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $function$
declare
  v_desde date := coalesce(p_desde, date_trunc('month', current_date)::date);
  v_hasta date := coalesce(p_hasta, current_date);
  v_base jsonb;
  v_ingresos numeric := 0;
  v_costo numeric := 0;
  v_gastos_cv numeric := 0;
  v_dist numeric := 0;
  v_adm numeric := 0;
  v_otros numeric := 0;
  v_noop numeric := 0;
  v_ub numeric := 0;
  v_uo numeric := 0;
  v_un numeric := 0;
  v_mb numeric := 0;
  v_mo numeric := 0;
  v_mn numeric := 0;
  v_num_ventas numeric := 0;
  v_productos numeric := 0;
  v_ticket numeric := 0;
begin
  perform public.fn_fin_guardia(p_id_tienda);
  if v_hasta < v_desde then
    raise exception 'Fecha hasta debe ser posterior a fecha desde';
  end if;

  v_base := public._fin_resumen_base_ingresos_ov(p_id_tienda, v_desde, v_hasta);

  -- Ingreso real de las ventas completadas y pagadas: mismas líneas que usa el
  -- costo de ventas. Antes se sumaba `ov.importe_total`, nulo en newa.
  select coalesce(sum(r.ingresos_totales), 0)
    into v_ingresos
  from public.fn_reporte_ventas_gananciasv5(
    p_id_tienda::integer, v_desde, v_hasta
  ) r;

  -- Tickets y unidades de esas mismas ventas, para que ticket promedio y
  -- productos vendidos no queden en 0 cuando `importe_total` está nulo.
  select count(distinct o.id), coalesce(sum(ep.cantidad), 0)
    into v_num_ventas, v_productos
  from public.app_dat_operaciones o
  join public.app_dat_operacion_venta ov on ov.id_operacion = o.id
  join public.app_dat_extraccion_productos ep on ep.id_operacion = o.id
  join public.app_dat_estado_operacion eo on eo.id_operacion = o.id
  where o.id_tienda = p_id_tienda
    and o.created_at::date between v_desde and v_hasta
    and eo.estado = 2
    and eo.id = (
      select max(e2.id) from public.app_dat_estado_operacion e2
      where e2.id_operacion = o.id
    )
    and ov.es_pagada = true
    and o.id_tipo_operacion = (
      select id from public.app_nom_tipo_operacion
      where lower(denominacion) = 'venta'
    );

  v_costo := coalesce((v_base ->> 'costo_ventas')::numeric, 0);
  v_gastos_cv := coalesce((v_base ->> 'gastos_costo_ventas')::numeric, 0);
  v_dist := coalesce((v_base ->> 'gastos_distribucion')::numeric, 0);
  v_adm := coalesce((v_base ->> 'gastos_administracion')::numeric, 0);
  v_otros := coalesce((v_base ->> 'gastos_otros_operativos')::numeric, 0);
  v_noop := coalesce((v_base ->> 'gastos_no_operativos')::numeric, 0);

  v_ub := v_ingresos - v_costo - v_gastos_cv;
  v_uo := v_ub - v_dist - v_adm - v_otros;
  v_un := v_uo - v_noop;
  v_mb := case when v_ingresos = 0 then 0 else round(v_ub / v_ingresos * 100, 2) end;
  v_mo := case when v_ingresos = 0 then 0 else round(v_uo / v_ingresos * 100, 2) end;
  v_mn := case when v_ingresos = 0 then 0 else round(v_un / v_ingresos * 100, 2) end;
  v_ticket := case when v_num_ventas > 0 then round(v_ingresos / v_num_ventas, 2) else 0 end;

  return v_base || jsonb_build_object(
    'ingresos', v_ingresos,
    'utilidad_bruta', v_ub,
    'utilidad_operativa', v_uo,
    'utilidad_neta', v_un,
    'margen_bruto_pct', v_mb,
    'margen_operativo_pct', v_mo,
    'margen_pct', v_mn,
    'total_ventas', v_num_ventas,
    'productos_vendidos', v_productos,
    'ticket_promedio', v_ticket
  );
end;
$function$;

revoke all on function public._fin_resumen_base(bigint, date, date)
  from public, anon, authenticated;
grant execute on function public._fin_resumen_base(bigint, date, date)
  to service_role;

revoke all on function public._fin_resumen_base_ingresos_ov(bigint, date, date)
  from public, anon, authenticated;
grant execute on function public._fin_resumen_base_ingresos_ov(bigint, date, date)
  to service_role;
