-- ============================================================================
-- Fix HL35 · Verificación: ingresos del resumen = ventas cobradas/completadas
-- ============================================================================
-- Solo lectura; se ejecuta con ROLLBACK por seguridad. Tienda 44, diciembre
-- 2026 (yoe@inventtia.com). Requiere que la venta tenga operación completada
-- (estado 2) y pagada, igual que fn_reporte_ventas_gananciasv5.
-- ============================================================================

begin;

create temp table ver8_resultados (
  orden serial primary key,
  prueba text not null,
  ok boolean not null,
  detalle text
) on commit drop;
grant all on ver8_resultados to authenticated;
grant usage, select on sequence ver8_resultados_orden_seq to authenticated;

create or replace function pg_temp.ver8_check(
  p_prueba text, p_ok boolean, p_detalle text default null
) returns void language sql security definer as $$
  insert into ver8_resultados(prueba, ok, detalle)
  values (p_prueba, coalesce(p_ok, false), p_detalle);
$$;
grant execute on function pg_temp.ver8_check(text, boolean, text) to authenticated;

select set_config(
  'request.jwt.claims',
  '{"sub":"78e9c146-bf58-4e50-829b-9e2706812a81","role":"authenticated"}',
  true
);
set local role authenticated;

do $$
declare
  v_res jsonb;
  v_tend jsonb;
  v_ingresos numeric;
  v_costo numeric;
  v_bruta numeric;
  v_neta numeric;
  v_costo_funcion numeric;
  v_dist numeric;
  v_adm numeric;
  v_otros numeric;
  v_noop numeric;
begin
  v_res := public.fn_fin_resumen(44, '2026-12-01', '2026-12-31');
  select coalesce(sum(r.ingresos_totales), 0)
    into v_ingresos
  from public.fn_reporte_ventas_gananciasv5(44, '2026-12-01', '2026-12-31') r;

  v_costo := (v_res ->> 'costo_ventas')::numeric;
  v_costo_funcion := (v_res ->> 'gastos_costo_ventas')::numeric;
  v_dist := (v_res ->> 'gastos_distribucion')::numeric;
  v_adm := (v_res ->> 'gastos_administracion')::numeric;
  v_otros := (v_res ->> 'gastos_otros_operativos')::numeric;
  v_noop := (v_res ->> 'gastos_no_operativos')::numeric;
  v_bruta := (v_res ->> 'utilidad_bruta')::numeric;
  v_neta := (v_res ->> 'utilidad_neta')::numeric;
  v_tend := public.fn_fin_tendencias(44, 2);

  perform pg_temp.ver8_check(
    'ingresos del resumen = ingresos de ventas completadas y pagadas',
    (v_res ->> 'ingresos')::numeric = v_ingresos,
    format('resumen=%s reporte=%s', v_res ->> 'ingresos', v_ingresos)
  );
  perform pg_temp.ver8_check(
    'ingresos mayores que 0 en la tienda 44',
    (v_res ->> 'ingresos')::numeric > 0,
    v_res ->> 'ingresos'
  );
  perform pg_temp.ver8_check(
    'utilidad bruta = ingresos - costo de ventas - gastos función costo de ventas',
    abs(v_bruta - (v_ingresos - v_costo - v_costo_funcion)) < 0.01,
    format('bruta=%s', v_bruta)
  );
  perform pg_temp.ver8_check(
    'utilidad neta = bruta - distribución - administración - otros - no operativos',
    abs(v_neta - (v_bruta - v_dist - v_adm - v_otros - v_noop)) < 0.01,
    format('neta=%s', v_neta)
  );
  perform pg_temp.ver8_check(
    'tendencia del mes = resumen (ventas y utilidad)',
    (v_tend -> 'serie' -> 1 ->> 'ventas')::numeric = (v_res ->> 'ingresos')::numeric
      and abs(
        (v_tend -> 'serie' -> 1 ->> 'utilidad')::numeric - v_neta
      ) < 0.01,
    format(
      'tendencia_ventas=%s tendencia_utilidad=%s',
      v_tend -> 'serie' -> 1 ->> 'ventas',
      v_tend -> 'serie' -> 1 ->> 'utilidad'
    )
  );
  perform pg_temp.ver8_check(
    'total de ventas y productos vendidos salen de las ventas pagadas',
    (v_res ->> 'total_ventas')::numeric > 0
      and (v_res ->> 'productos_vendidos')::numeric > 0,
    format(
      'ventas=%s productos=%s',
      v_res ->> 'total_ventas',
      v_res ->> 'productos_vendidos'
    )
  );
end $$;

select coalesce(
  jsonb_agg(jsonb_build_object('prueba', prueba, 'ok', ok, 'detalle', detalle) order by orden),
  '[]'::jsonb
) as resultados
from ver8_resultados;

rollback;
