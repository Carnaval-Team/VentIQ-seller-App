-- app_nom_naturaleza_costo: el id no tenía default.
--
-- Síntoma: 23505 "duplicate key value violates unique constraint
-- app_nom_naturaleza_costo_pkey" al inicializar el sistema financiero.
--
-- Causa: `FinancialService.createStandardCostNatures` insertaba filas con
-- `id: 1` e `id: 2` fijas. Si ya existían (siempre), el insert choca. Además
-- `CostosNomencladorService.crearNaturaleza` calculaba `max(id)+1` en cliente,
-- que se rompe si se borra una fila intermedia.
--
-- Arreglo estructural: secuencia propia con default y `nextval` para que el
-- cliente pueda insertar sin id. Los clientes dejan de enviarlo.
-- No borra ni reescribe datos.

create sequence if not exists public.app_nom_naturaleza_costo_id_seq;

-- Sincronizar con el máximo real para que el primer nextval no choque.
select setval(
    'public.app_nom_naturaleza_costo_id_seq',
    coalesce((select max(id) from public.app_nom_naturaleza_costo), 0) + 1,
    false
);

alter table public.app_nom_naturaleza_costo
    alter column id set default nextval('public.app_nom_naturaleza_costo_id_seq');

alter sequence public.app_nom_naturaleza_costo_id_seq
    owned by public.app_nom_naturaleza_costo.id;

-- Unicidad de la denominación: evita "Gasto" duplicado por otra vía.
create unique index if not exists ux_naturaleza_costo_denominacion
    on public.app_nom_naturaleza_costo (lower(btrim(denominacion)));

grant usage, select on sequence public.app_nom_naturaleza_costo_id_seq to authenticated;