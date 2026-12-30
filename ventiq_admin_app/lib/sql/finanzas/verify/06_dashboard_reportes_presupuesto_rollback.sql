-- ============================================================================
-- Fase 5 · Verificación en newa con ROLLBACK
-- ============================================================================
-- Ejecutar como postgres (SQL editor) en newa. NO COMMIT: todo se revierte.
-- Simula usuarios con request.jwt.claims y SET LOCAL ROLE authenticated.
-- Devuelve una fila por comprobación (prueba, ok, detalle).
-- ============================================================================

begin;

create temp table fin5_resultados (
  orden serial primary key,
  prueba text not null,
  ok boolean not null,
  detalle text
) on commit drop;
grant all on fin5_resultados to authenticated;
grant usage, select on sequence fin5_resultados_orden_seq to authenticated;

create or replace function pg_temp.fin5_check(
  p_prueba text,
  p_ok boolean,
  p_detalle text default null
) returns void language sql security definer as $$
  insert into fin5_resultados(prueba, ok, detalle)
  values (p_prueba, coalesce(p_ok, false), p_detalle);
$$;
grant execute on function pg_temp.fin5_check(text, boolean, text) to authenticated;

-- Usuarios existentes para simular auditor y supervisor de la tienda 44.
insert into public.auditor (id, uuid, id_tienda)
values (
  (select coalesce(max(id), 0) + 1 from public.auditor),
  'efcab1e9-4290-419b-a92c-d181973daa41',
  44
);
insert into public.app_dat_supervisor (id, uuid, id_tienda)
values (
  (select coalesce(max(id), 0) + 1 from public.app_dat_supervisor),
  '2f29fed6-e1d8-44d3-b5e4-5268dadad8a3',
  44
);

create temp table fin5_esperado as
select
  coalesce(sum(monto), 0) as gastos,
  coalesce(sum(monto) filter (
    where coalesce(relacion_operacion, 'operativo') <> 'no_operativo'
  ), 0) as gastos_op,
  coalesce(sum(monto) filter (
    where relacion_operacion = 'no_operativo'
  ), 0) as gastos_noop,
  coalesce(sum(monto) filter (
    where coalesce(relacion_operacion, 'operativo') <> 'no_operativo'
      and funcion = 'costo_ventas'
  ), 0) as gastos_cv
from public.app_v_gasto_confirmado
where id_tienda = 44
  and fecha between '2026-12-01' and '2026-12-31';
grant select on fin5_esperado to authenticated;

-- ---------------------------------------------------------------------------
-- 1. Auditor: puede leer resumen, presupuesto y tendencias; no puede escribir
-- ---------------------------------------------------------------------------
select set_config(
  'request.jwt.claims',
  '{"sub":"efcab1e9-4290-419b-a92c-d181973daa41","role":"authenticated"}',
  true
);
set local role authenticated;

do $$
declare
  v jsonb;
  v_lista jsonb;
  v_presupuesto jsonb;
  e fin5_esperado%rowtype;
  v_denegado boolean := false;
  v_hint text;
begin
  v := public.fn_fin_resumen(44, '2026-12-01', '2026-12-31');
  select * into e from fin5_esperado;
  perform pg_temp.fin5_check('auditor: fn_fin_resumen permitido', v ? 'gastos', null);
  perform pg_temp.fin5_check(
    'resumen: gastos coincide con los gastos confirmados',
    (v ->> 'gastos')::numeric = e.gastos,
    format('resumen=%s esperado=%s', v ->> 'gastos', e.gastos)
  );
  perform pg_temp.fin5_check(
    'resumen: utilidad bruta = ingresos - costo ventas - gastos función costo ventas',
    abs((v ->> 'utilidad_bruta')::numeric
        - ((v ->> 'ingresos')::numeric - (v ->> 'costo_ventas')::numeric
           - (v ->> 'gastos_costo_ventas')::numeric)) < 0.01,
    format('bruta=%s', v ->> 'utilidad_bruta')
  );
  perform pg_temp.fin5_check(
    'resumen: utilidad operativa = bruta - distribución - administración - otros',
    abs((v ->> 'utilidad_operativa')::numeric
        - ((v ->> 'utilidad_bruta')::numeric
           - (v ->> 'gastos_distribucion')::numeric
           - (v ->> 'gastos_administracion')::numeric
           - (v ->> 'gastos_otros_operativos')::numeric)) < 0.01,
    format('operativa=%s', v ->> 'utilidad_operativa')
  );
  perform pg_temp.fin5_check(
    'resumen: utilidad neta = operativa - gastos no operativos',
    abs((v ->> 'utilidad_neta')::numeric
        - ((v ->> 'utilidad_operativa')::numeric
           - (v ->> 'gastos_no_operativos')::numeric)) < 0.01,
    format('neta=%s', v ->> 'utilidad_neta')
  );
  perform pg_temp.fin5_check(
    'resumen: gastos operativos + no operativos = gastos',
    (v ->> 'gastos_operativos')::numeric + (v ->> 'gastos_no_operativos')::numeric
      = (v ->> 'gastos')::numeric,
    null
  );
  perform pg_temp.fin5_check(
    'resumen: suma por naturaleza = gastos',
    (select coalesce(sum((x ->> 'monto')::numeric), 0)
       from jsonb_array_elements(v -> 'gastos_por_naturaleza') x) = (v ->> 'gastos')::numeric,
    null
  );
  perform pg_temp.fin5_check(
    'resumen: suma por función = gastos',
    (select coalesce(sum((x ->> 'monto')::numeric), 0)
       from jsonb_array_elements(v -> 'gastos_por_funcion') x) = (v ->> 'gastos')::numeric,
    null
  );
  perform pg_temp.fin5_check(
    'resumen: suma por comportamiento = gastos',
    (select coalesce(sum((x ->> 'monto')::numeric), 0)
       from jsonb_array_elements(v -> 'gastos_por_comportamiento') x) = (v ->> 'gastos')::numeric,
    null
  );
  perform pg_temp.fin5_check(
    'resumen: suma por relación = gastos',
    (select coalesce(sum((x ->> 'monto')::numeric), 0)
       from jsonb_array_elements(v -> 'gastos_por_relacion') x) = (v ->> 'gastos')::numeric,
    null
  );
  perform pg_temp.fin5_check(
    'resumen: margen bruto y operativo separados del neto',
    v ? 'margen_bruto_pct' and v ? 'margen_operativo_pct' and v ? 'margen_pct',
    null
  );

  v_lista := public.fn_gasto_listar(
    44, '2026-12-01', '2026-12-31', 'confirmado',
    null, null, null, null, null, 50, 0
  );
  v_presupuesto := public.fn_fin_presupuesto_vs_real(44, '2026-12-01');
  perform pg_temp.fin5_check(
    'listado: total_cup coincide con el resumen',
    (v_lista ->> 'total_cup')::numeric = (v ->> 'gastos')::numeric,
    format('listado=%s resumen=%s', v_lista ->> 'total_cup', v ->> 'gastos')
  );
  perform pg_temp.fin5_check(
    'listado: suma de la dimensión función coincide con el resumen',
    (select coalesce(sum((x ->> 'monto_cup')::numeric), 0)
       from jsonb_array_elements(v_lista -> 'por_dimension' -> 'funcion') x)
      = (v ->> 'gastos')::numeric,
    null
  );
  perform pg_temp.fin5_check(
    'presupuesto: total_real coincide con el resumen',
    (v_presupuesto ->> 'total_real')::numeric = (v ->> 'gastos')::numeric,
    null
  );
  perform pg_temp.fin5_check(
    'auditor: puede leer presupuesto vs real',
    (v_presupuesto ? 'total_real'),
    null
  );

  v := public.fn_fin_tendencias(44, 2);
  perform pg_temp.fin5_check(
    'tendencias: la serie incluye costo de ventas y utilidad con costo',
    jsonb_array_length(v -> 'serie') = 2
      and (v -> 'serie' -> 1 ? 'costo_ventas')
      and abs(
        ((v -> 'serie' -> 1) ->> 'utilidad')::numeric
        - (((v -> 'serie' -> 1) ->> 'ventas')::numeric
           - ((v -> 'serie' -> 1) ->> 'costo_ventas')::numeric
           - ((v -> 'serie' -> 1) ->> 'gastos')::numeric)
      ) < 0.01,
    (v -> 'serie' -> 1)::text
  );

  begin
    perform public.fn_fin_presupuesto_guardar(44, '2026-12-01', 26, 80);
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    v_denegado := (v_hint = 'PRESUPUESTO_SIN_PERMISO')
      or (sqlerrm like '%Solo el dueño o un gerente%');
  end;
  perform pg_temp.fin5_check(
    'auditor: no puede guardar presupuesto',
    v_denegado,
    v_hint
  );
end $$;

-- ---------------------------------------------------------------------------
-- 2. Supervisor: la ruta no lo permite y la guardia debe rechazarlo
-- ---------------------------------------------------------------------------
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"2f29fed6-e1d8-44d3-b5e4-5268dadad8a3","role":"authenticated"}',
  true
);
set local role authenticated;

do $$
declare
  v_denegado boolean := false;
begin
  begin
    perform public.fn_fin_resumen(44, '2026-12-01', '2026-12-31');
  exception when others then
    v_denegado := sqlerrm like '%Acceso denegado%';
  end;
  perform pg_temp.fin5_check(
    'supervisor: no puede leer finanzas de la tienda',
    v_denegado,
    null
  );
end $$;

-- ---------------------------------------------------------------------------
-- 3. Dueño: presupuesto por categoría, copia y bloqueo de escritura directa
-- ---------------------------------------------------------------------------
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"78e9c146-bf58-4e50-829b-9e2706812a81","role":"authenticated"}',
  true
);
set local role authenticated;

do $$
declare
  v_sub bigint;
  v_real numeric;
  v_guardar jsonb;
  v_vs jsonb;
  v_fila jsonb;
  v_copiar jsonb;
  v_eliminar jsonb;
  v_denegado boolean := false;
  e fin5_esperado%rowtype;
begin
  select * into e from fin5_esperado;
  select g.id_subcategoria_gasto, sum(g.monto)
    into v_sub, v_real
  from public.app_v_gasto_confirmado g
  where g.id_tienda = 44
    and g.fecha >= '2026-12-01' and g.fecha < '2027-01-01'
    and g.id_subcategoria_gasto is not null
  group by g.id_subcategoria_gasto
  order by sum(g.monto) desc
  limit 1;
  if v_sub is null then
    v_sub := 1;
    v_real := 0;
  end if;

  v_guardar := public.fn_fin_presupuesto_guardar(
    44, '2026-12-01', v_sub, v_real + 50
  );
  perform pg_temp.fin5_check(
    'dueño: guarda presupuesto por categoría',
    (v_guardar ->> 'id_subcategoria_gasto')::bigint = v_sub
      and (v_guardar ->> 'monto')::numeric = v_real + 50,
    v_guardar::text
  );

  v_vs := public.fn_fin_presupuesto_vs_real(44, '2026-12-01');
  select x into v_fila
  from jsonb_array_elements(v_vs -> 'filas') x
  where (x ->> 'id_subcategoria_gasto')::bigint = v_sub
  limit 1;
  perform pg_temp.fin5_check(
    'presupuesto: real de la categoría coincide con sus gastos',
    v_fila is not null and (v_fila ->> 'real')::numeric = v_real,
    v_fila::text
  );
  perform pg_temp.fin5_check(
    'presupuesto: total_real coincide con los gastos del periodo',
    (v_vs ->> 'total_real')::numeric = e.gastos,
    format('total_real=%s esperado=%s', v_vs ->> 'total_real', e.gastos)
  );
  perform pg_temp.fin5_check(
    'presupuesto: desviación = real - presupuesto',
    (v_fila ->> 'desviacion')::numeric = v_real - (v_real + 50),
    null
  );

  v_copiar := public.fn_fin_presupuesto_copiar(44, '2027-01-01');
  perform pg_temp.fin5_check(
    'presupuesto: copia del mes anterior',
    (v_copiar ->> 'copiadas')::int = 1
      and (v_copiar ->> 'destino')::date = '2027-01-01',
    v_copiar::text
  );
  perform pg_temp.fin5_check(
    'presupuesto: repetir la copia no duplica líneas',
    (public.fn_fin_presupuesto_copiar(44, '2027-01-01') ->> 'copiadas')::int = 0,
    null
  );

  begin
    insert into public.app_cont_presupuesto (
      id_tienda, periodo, id_subcategoria_gasto, monto, moneda, uuid_usuario
    ) values (44, '2026-12-01', v_sub, 1, 'CUP', auth.uid());
  exception when others then
    v_denegado := true;
  end;
  perform pg_temp.fin5_check(
    'RLS: authenticated no escribe directo en presupuesto',
    v_denegado,
    null
  );

  v_eliminar := public.fn_fin_presupuesto_guardar(
    44, '2026-12-01', v_sub, null
  );
  perform pg_temp.fin5_check(
    'dueño: quita el presupuesto con monto nulo',
    coalesce((v_eliminar ->> 'eliminado')::boolean, false),
    v_eliminar::text
  );
end $$;

reset role;

select coalesce(
  jsonb_agg(
    jsonb_build_object(
      'prueba', prueba,
      'ok', ok,
      'detalle', detalle
    ) order by orden
  ),
  '[]'::jsonb
) as resultados
from fin5_resultados;

rollback;
