-- =============================================================================
-- Listas de precios por TPV — F1.3 RPC de gestión
-- Plan: tasks/plan_listas_precios_tpv.md §3.2 · Contrato: 00_contrato.md §3
-- Requiere: 01_tablas_listas_precio.sql, 02_helpers_listas_precio.sql
-- Entorno: newa (mcp__supabase-debug__*) y entrega para main. Idempotente.
--
-- Todas: SECURITY DEFINER, search_path = pg_catalog, guarda de rol+tienda,
-- sin ejecución para anon, idempotencia por client_uuid y evento de historial
-- en la misma transacción.
-- =============================================================================
begin;

-- -----------------------------------------------------------------------------
-- 1. Cabecera: crear, editar, activar/desactivar
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_guardar(
    p_client_uuid uuid,
    p_id_lista    bigint,
    p_id_tienda   bigint,
    p_nombre      text,
    p_descripcion text,
    p_es_activa   boolean default true,
    p_origen      text    default 'admin'
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_replay     jsonb;
    v_tienda     bigint;
    v_id         bigint := p_id_lista;
    v_anterior   jsonb;
    v_activa_ant boolean;
    v_activa_new boolean;
    v_origen     text := case when p_origen = 'admin_lite' then 'admin_lite' else 'admin' end;
    v_result     jsonb;
begin
    v_replay := public.fn_lista_precio_idempotencia_abrir(
        p_client_uuid, 'lista_precio_guardar',
        jsonb_build_object('id_lista', p_id_lista, 'id_tienda', p_id_tienda,
                           'nombre', left(coalesce(p_nombre, ''), 120),
                           'es_activa', p_es_activa));
    if v_replay is not null then
        return v_replay;
    end if;

    if p_nombre is null or btrim(p_nombre) = '' then
        raise exception 'Nombre de lista requerido' using errcode = '22023';
    end if;

    if p_id_lista is null then
        -- Alta
        v_tienda := p_id_tienda;
        perform public.fn_lista_precio_exigir_escritura(v_tienda);

        insert into public.app_dat_lista_precio
            (id_tienda, nombre, descripcion, es_activa, created_by, updated_by)
        values
            (v_tienda, btrim(p_nombre), p_descripcion,
             coalesce(p_es_activa, true), auth.uid(), auth.uid())
        returning id into v_id;

        perform public.fn_lista_precio_evento(
            v_id, null, null, 'crear_lista', null,
            jsonb_build_object('nombre', btrim(p_nombre),
                               'descripcion', p_descripcion,
                               'es_activa', coalesce(p_es_activa, true)),
            v_origen, p_client_uuid);
    else
        -- Edición
        select lp.id_tienda,
               jsonb_build_object('nombre', lp.nombre,
                                  'descripcion', lp.descripcion,
                                  'es_activa', lp.es_activa),
               lp.es_activa
          into v_tienda, v_anterior, v_activa_ant
          from public.app_dat_lista_precio lp
         where lp.id = v_id
           and lp.deleted_at is null;

        if v_tienda is null then
            raise exception 'Lista inexistente' using errcode = '22023';
        end if;
        perform public.fn_lista_precio_exigir_escritura(v_tienda);

        v_activa_new := coalesce(p_es_activa, v_activa_ant);

        update public.app_dat_lista_precio
           set nombre      = btrim(p_nombre),
               descripcion = p_descripcion,
               es_activa   = v_activa_new,
               updated_by  = auth.uid()
         where id = v_id;

        perform public.fn_lista_precio_evento(
            v_id, null, null, 'editar_lista', v_anterior,
            jsonb_build_object('nombre', btrim(p_nombre),
                               'descripcion', p_descripcion,
                               'es_activa', v_activa_new),
            v_origen, p_client_uuid);

        if v_activa_new is distinct from v_activa_ant then
            perform public.fn_lista_precio_evento(
                v_id, null, null,
                case when v_activa_new then 'activar' else 'desactivar' end,
                jsonb_build_object('es_activa', v_activa_ant),
                jsonb_build_object('es_activa', v_activa_new),
                v_origen, p_client_uuid);
        end if;
    end if;

    v_result := jsonb_build_object('success', true, 'id_lista', v_id);
    return public.fn_lista_precio_idempotencia_cerrar(p_client_uuid, v_result);

exception
    when unique_violation then
        raise exception 'Ya existe una lista con ese nombre en la tienda'
            using errcode = '23505';
end
$fn$;

comment on function public.fn_lista_precio_guardar(uuid, bigint, bigint, text, text, boolean, text) is
    'Crea o edita la cabecera de una lista y registra el historial.';

-- -----------------------------------------------------------------------------
-- 2. Lote de productos: altas, cambios y bajas (base de la edición manual,
--    del «quitar en lote» y de la importación Excel).
--    p_items = [{"id_producto": 1, "usd": 4.00}, {"id_producto": 2, "usd": null}]
--    usd = null quita el producto. Lote atómico: valida todo antes de mutar (S7).
--    p_origen: admin | admin_lite | importar | sistema
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_items_guardar(
    p_client_uuid uuid,
    p_id_lista    bigint,
    p_items       jsonb,
    p_origen      text default 'admin'
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_replay     jsonb;
    v_tienda     bigint;
    v_lote       uuid := gen_random_uuid();
    v_item       jsonb;
    v_idp        bigint;
    v_usd        numeric;
    v_anterior   numeric;
    v_altas      integer := 0;
    v_cambios    integer := 0;
    v_bajas      integer := 0;
    v_origen     text := case when p_origen = 'admin_lite' then 'admin_lite'
                              when p_origen = 'sistema'   then 'sistema'
                              else 'admin' end;
    v_accion_alta   text := case when p_origen = 'importar' then 'importar' else 'agregar_producto' end;
    v_accion_cambio text := case when p_origen = 'importar' then 'importar' else 'cambiar_precio' end;
    v_result     jsonb;
begin
    v_replay := public.fn_lista_precio_idempotencia_abrir(
        p_client_uuid, 'lista_precio_items_guardar',
        jsonb_build_object('id_lista', p_id_lista, 'items', p_items, 'origen', p_origen));
    if v_replay is not null then
        return v_replay;
    end if;

    if p_items is null or jsonb_typeof(p_items) <> 'array' then
        raise exception 'p_items debe ser un arreglo' using errcode = '22023';
    end if;

    v_tienda := public.fn_lista_precio_tienda(p_id_lista);
    if v_tienda is null then
        raise exception 'Lista inexistente' using errcode = '22023';
    end if;
    if exists (select 1 from public.app_dat_lista_precio lp
                where lp.id = p_id_lista and lp.deleted_at is not null) then
        raise exception 'Lista eliminada' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_escritura(v_tienda);

    -- Pasada 1: validar el lote completo sin mutar nada.
    for v_item in select jsonb_array_elements(p_items) loop
        begin
            v_idp := nullif(v_item ->> 'id_producto', '')::bigint;
        exception
            when others then
                raise exception 'id_producto no es un entero valido' using errcode = '22023';
        end;

        if v_idp is null then
            raise exception 'id_producto requerido' using errcode = '22023';
        end if;

        if not exists (select 1 from public.app_dat_producto pr
                        where pr.id = v_idp
                          and pr.id_tienda = v_tienda
                          and pr.deleted_at is null) then
            raise exception 'El producto % no pertenece a la tienda o esta borrado', v_idp
                using errcode = '22023';
        end if;

        if v_item ? 'usd' and nullif(v_item ->> 'usd', '') is not null then
            begin
                v_usd := (v_item ->> 'usd')::numeric;
            exception
                when others then
                    raise exception 'USD no numerico para el producto %', v_idp using errcode = '22023';
            end;
            if v_usd <= 0 or v_usd = 'NaN'::numeric then
                raise exception 'USD invalido para el producto %', v_idp using errcode = '22023';
            end if;
        end if;
    end loop;

    -- Pasada 2: aplicar.
    for v_item in select jsonb_array_elements(p_items) loop
        v_idp := (v_item ->> 'id_producto')::bigint;
        v_usd := nullif(v_item ->> 'usd', '')::numeric;

        select p.precio_venta_usd into v_anterior
          from public.app_dat_lista_precio_producto p
         where p.id_lista = p_id_lista
           and p.id_producto = v_idp;

        if v_usd is null then
            if v_anterior is not null then
                delete from public.app_dat_lista_precio_producto
                 where id_lista = p_id_lista and id_producto = v_idp;
                v_bajas := v_bajas + 1;
                perform public.fn_lista_precio_evento(
                    p_id_lista, v_idp, null, 'quitar_producto',
                    jsonb_build_object('usd', v_anterior), null,
                    v_origen, p_client_uuid, v_lote);
            end if;
        elsif v_anterior is null then
            insert into public.app_dat_lista_precio_producto
                (id_lista, id_producto, precio_venta_usd, created_by, updated_by)
            values (p_id_lista, v_idp, v_usd, auth.uid(), auth.uid());
            v_altas := v_altas + 1;
            perform public.fn_lista_precio_evento(
                p_id_lista, v_idp, null, v_accion_alta, null,
                jsonb_build_object('usd', v_usd), v_origen, p_client_uuid, v_lote);
        elsif v_anterior is distinct from v_usd then
            update public.app_dat_lista_precio_producto
               set precio_venta_usd = v_usd,
                   updated_by = auth.uid()
             where id_lista = p_id_lista and id_producto = v_idp;
            v_cambios := v_cambios + 1;
            perform public.fn_lista_precio_evento(
                p_id_lista, v_idp, null, v_accion_cambio,
                jsonb_build_object('usd', v_anterior),
                jsonb_build_object('usd', v_usd), v_origen, p_client_uuid, v_lote);
        end if;
    end loop;

    v_result := jsonb_build_object(
        'success', true, 'id_lista', p_id_lista, 'id_lote', v_lote,
        'altas', v_altas, 'cambios', v_cambios, 'bajas', v_bajas);
    return public.fn_lista_precio_idempotencia_cerrar(p_client_uuid, v_result);
end
$fn$;

comment on function public.fn_lista_precio_items_guardar(uuid, bigint, jsonb, text) is
    'Lote atómico de altas/cambios/bajas de productos de una lista. Base de la importación.';

-- -----------------------------------------------------------------------------
-- 3. Agregar por categoría / subcategoría (D27, S13)
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_agregar_categoria(
    p_client_uuid     uuid,
    p_id_lista        bigint,
    p_id_categoria    bigint,
    p_id_subcategoria bigint  default null,
    p_solo_nuevos     boolean default true,
    p_origen          text    default 'admin'
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_replay     jsonb;
    v_tienda     bigint;
    v_lote       uuid := gen_random_uuid();
    v_agregados  integer := 0;
    v_presentes  integer := 0;
    v_sin        jsonb := '[]'::jsonb;
    v_origen     text := case when p_origen = 'admin_lite' then 'admin_lite' else 'admin' end;
    r            record;
    v_usd        numeric;
    v_anterior   numeric;
    v_result     jsonb;
begin
    v_replay := public.fn_lista_precio_idempotencia_abrir(
        p_client_uuid, 'lista_precio_agregar_categoria',
        jsonb_build_object('id_lista', p_id_lista, 'id_categoria', p_id_categoria,
                           'id_subcategoria', p_id_subcategoria,
                           'solo_nuevos', p_solo_nuevos));
    if v_replay is not null then
        return v_replay;
    end if;

    v_tienda := public.fn_lista_precio_tienda(p_id_lista);
    if v_tienda is null then
        raise exception 'Lista inexistente' using errcode = '22023';
    end if;
    if exists (select 1 from public.app_dat_lista_precio lp
                where lp.id = p_id_lista and lp.deleted_at is not null) then
        raise exception 'Lista eliminada' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_escritura(v_tienda);

    if p_id_categoria is null then
        raise exception 'Categoria requerida' using errcode = '22023';
    end if;

    for r in
        select pr.id, pb.precio_venta_usd
          from public.app_dat_producto pr
          left join public.app_v_precio_venta_base_vigente pb on pb.id_producto = pr.id
         where pr.id_tienda = v_tienda
           and pr.deleted_at is null
           and pr.id_categoria = p_id_categoria
           and (p_id_subcategoria is null
                or exists (select 1 from public.app_dat_productos_subcategorias ps
                            where ps.id_producto = pr.id
                              and ps.id_sub_categoria = p_id_subcategoria))
         order by pr.id
    loop
        v_usd := r.precio_venta_usd;
        if v_usd is null or v_usd <= 0 then
            v_sin := v_sin || to_jsonb(r.id);
            continue;
        end if;

        select p.precio_venta_usd into v_anterior
          from public.app_dat_lista_precio_producto p
         where p.id_lista = p_id_lista and p.id_producto = r.id;

        if v_anterior is not null then
            if p_solo_nuevos then
                v_presentes := v_presentes + 1;
                continue;
            elsif v_anterior = v_usd then
                v_presentes := v_presentes + 1;
                continue;
            else
                update public.app_dat_lista_precio_producto
                   set precio_venta_usd = v_usd, updated_by = auth.uid()
                 where id_lista = p_id_lista and id_producto = r.id;
                perform public.fn_lista_precio_evento(
                    p_id_lista, r.id, null, 'cambiar_precio',
                    jsonb_build_object('usd', v_anterior),
                    jsonb_build_object('usd', v_usd), v_origen, p_client_uuid, v_lote);
                v_agregados := v_agregados + 1;
                continue;
            end if;
        end if;

        insert into public.app_dat_lista_precio_producto
            (id_lista, id_producto, precio_venta_usd, created_by, updated_by)
        values (p_id_lista, r.id, v_usd, auth.uid(), auth.uid());
        perform public.fn_lista_precio_evento(
            p_id_lista, r.id, null, 'agregar_producto', null,
            jsonb_build_object('usd', v_usd), v_origen, p_client_uuid, v_lote);
        v_agregados := v_agregados + 1;
    end loop;

    v_result := jsonb_build_object(
        'success', true, 'id_lista', p_id_lista, 'id_lote', v_lote,
        'agregados', v_agregados, 'ya_presentes', v_presentes,
        'sin_precio_usd', v_sin);
    return public.fn_lista_precio_idempotencia_cerrar(p_client_uuid, v_result);
end
$fn$;

comment on function public.fn_lista_precio_agregar_categoria(uuid, bigint, bigint, bigint, boolean, text) is
    'D27: agrega los productos de una categoría con el USD general vigente; los que no tienen USD van en sin_precio_usd.';

-- -----------------------------------------------------------------------------
-- 4. Ajuste porcentual masivo (D27, S14, S15)
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_ajuste_porcentaje(
    p_client_uuid  uuid,
    p_id_lista     bigint,
    p_porcentaje   numeric,
    p_ids_producto bigint[] default null,
    p_origen       text     default 'admin'
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_replay   jsonb;
    v_tienda   bigint;
    v_lote     uuid := gen_random_uuid();
    v_afect    integer := 0;
    v_origen   text := case when p_origen = 'admin_lite' then 'admin_lite' else 'admin' end;
    r          record;
    v_nuevo    numeric;
    v_items    jsonb := '[]'::jsonb;
    v_el       jsonb;
    v_result   jsonb;
begin
    v_replay := public.fn_lista_precio_idempotencia_abrir(
        p_client_uuid, 'lista_precio_ajuste_porcentaje',
        jsonb_build_object('id_lista', p_id_lista, 'porcentaje', p_porcentaje,
                           'ids', to_jsonb(p_ids_producto)));
    if v_replay is not null then
        return v_replay;
    end if;

    if p_porcentaje is null or p_porcentaje <= -100 then
        raise exception 'Porcentaje fuera de rango' using errcode = '22023';
    end if;

    v_tienda := public.fn_lista_precio_tienda(p_id_lista);
    if v_tienda is null then
        raise exception 'Lista inexistente' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_escritura(v_tienda);

    -- Pasada 1: calcular y validar TODO el lote antes de escribir (S15).
    for r in
        select p.id_producto, p.precio_venta_usd
          from public.app_dat_lista_precio_producto p
         where p.id_lista = p_id_lista
           and (p_ids_producto is null or p.id_producto = any(p_ids_producto))
         order by p.id_producto
    loop
        v_nuevo := round(r.precio_venta_usd * (1 + p_porcentaje / 100.0), 2);
        if v_nuevo is null or v_nuevo <= 0 then
            raise exception 'El ajuste deja el producto % en un precio invalido', r.id_producto
                using errcode = '22023';
        end if;
        v_items := v_items || jsonb_build_object(
            'id_producto', r.id_producto,
            'anterior', r.precio_venta_usd,
            'nuevo', v_nuevo);
    end loop;

    -- Pasada 2: aplicar.
    for v_el in select jsonb_array_elements(v_items) loop
        update public.app_dat_lista_precio_producto
           set precio_venta_usd = (v_el ->> 'nuevo')::numeric,
               updated_by = auth.uid()
         where id_lista = p_id_lista
           and id_producto = (v_el ->> 'id_producto')::bigint;
        perform public.fn_lista_precio_evento(
            p_id_lista, (v_el ->> 'id_producto')::bigint, null, 'ajuste_masivo',
            jsonb_build_object('usd', (v_el ->> 'anterior')::numeric),
            jsonb_build_object('usd', (v_el ->> 'nuevo')::numeric, 'porcentaje', p_porcentaje),
            v_origen, p_client_uuid, v_lote);
        v_afect := v_afect + 1;
    end loop;

    v_result := jsonb_build_object(
        'success', true, 'id_lista', p_id_lista, 'id_lote', v_lote, 'afectados', v_afect);
    return public.fn_lista_precio_idempotencia_cerrar(p_client_uuid, v_result);
end
$fn$;

comment on function public.fn_lista_precio_ajuste_porcentaje(uuid, bigint, numeric, bigint[], text) is
    'D27: ajuste % sobre toda la lista o sobre una selección. Rechaza el lote completo si algún precio queda <= 0.';

-- -----------------------------------------------------------------------------
-- 5. Asignación de TPV (D1, S8, S9)
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_asignar_tpv(
    p_client_uuid uuid,
    p_id_lista    bigint,
    p_ids_tpv     bigint[],
    p_origen      text default 'admin'
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_replay     jsonb;
    v_tienda     bigint;
    v_tpv        bigint;
    v_asignados  integer := 0;
    v_quitados   integer := 0;
    v_origen     text := case when p_origen = 'admin_lite' then 'admin_lite' else 'admin' end;
    v_lista_nueva bigint[] := coalesce(p_ids_tpv, array[]::bigint[]);
    r            record;
    v_result     jsonb;
begin
    v_replay := public.fn_lista_precio_idempotencia_abrir(
        p_client_uuid, 'lista_precio_asignar_tpv',
        jsonb_build_object('id_lista', p_id_lista, 'ids_tpv', to_jsonb(v_lista_nueva)));
    if v_replay is not null then
        return v_replay;
    end if;

    v_tienda := public.fn_lista_precio_tienda(p_id_lista);
    if v_tienda is null then
        raise exception 'Lista inexistente' using errcode = '22023';
    end if;
    if exists (select 1 from public.app_dat_lista_precio lp
                where lp.id = p_id_lista and lp.deleted_at is not null) then
        raise exception 'Lista eliminada' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_escritura(v_tienda);

    -- Validación: TPV existente, de la misma tienda y sin otra lista (S8, S9).
    foreach v_tpv in array v_lista_nueva loop
        if not exists (select 1 from public.app_dat_tpv t
                        where t.id = v_tpv and t.id_tienda = v_tienda) then
            raise exception 'El TPV % no pertenece a la tienda o no existe', v_tpv
                using errcode = '22023';
        end if;
        if exists (select 1 from public.app_dat_lista_precio_tpv a
                    where a.id_tpv = v_tpv
                      and a.id_lista <> p_id_lista) then
            raise exception 'El TPV % ya tiene otra lista asignada', v_tpv
                using errcode = '22023';
        end if;
    end loop;

    -- Desasignar los que ya no vienen.
    for r in
        select a.id_tpv
          from public.app_dat_lista_precio_tpv a
         where a.id_lista = p_id_lista
           and not (a.id_tpv = any(v_lista_nueva))
         order by a.id_tpv
    loop
        delete from public.app_dat_lista_precio_tpv where id_tpv = r.id_tpv;
        perform public.fn_lista_precio_evento(
            p_id_lista, null, r.id_tpv, 'desasignar_tpv',
            jsonb_build_object('id_tpv', r.id_tpv), null, v_origen, p_client_uuid);
        v_quitados := v_quitados + 1;
    end loop;

    -- Asignar los nuevos.
    foreach v_tpv in array v_lista_nueva loop
        continue when exists (select 1 from public.app_dat_lista_precio_tpv a
                               where a.id_tpv = v_tpv and a.id_lista = p_id_lista);
        insert into public.app_dat_lista_precio_tpv (id_tpv, id_lista, assigned_by)
        values (v_tpv, p_id_lista, auth.uid())
        on conflict (id_tpv) do update
            set id_lista = excluded.id_lista,
                assigned_at = now(),
                assigned_by = excluded.assigned_by;
        perform public.fn_lista_precio_evento(
            p_id_lista, null, v_tpv, 'asignar_tpv', null,
            jsonb_build_object('id_tpv', v_tpv), v_origen, p_client_uuid);
        v_asignados := v_asignados + 1;
    end loop;

    v_result := jsonb_build_object(
        'success', true, 'id_lista', p_id_lista,
        'asignados', v_asignados, 'desasignados', v_quitados);
    return public.fn_lista_precio_idempotencia_cerrar(p_client_uuid, v_result);
end
$fn$;

comment on function public.fn_lista_precio_asignar_tpv(uuid, bigint, bigint[], text) is
    'D1: reemplaza el conjunto de TPV de una lista. Rechaza TPV de otra tienda o ya asignado a otra lista.';

-- -----------------------------------------------------------------------------
-- 6. Borrado lógico + desasignación
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_eliminar(
    p_client_uuid uuid,
    p_id_lista    bigint,
    p_origen      text default 'admin'
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_replay jsonb;
    v_tienda bigint;
    v_origen text := case when p_origen = 'admin_lite' then 'admin_lite' else 'admin' end;
    r        record;
    v_result jsonb;
begin
    v_replay := public.fn_lista_precio_idempotencia_abrir(
        p_client_uuid, 'lista_precio_eliminar',
        jsonb_build_object('id_lista', p_id_lista));
    if v_replay is not null then
        return v_replay;
    end if;

    select lp.id_tienda into v_tienda
      from public.app_dat_lista_precio lp
     where lp.id = p_id_lista and lp.deleted_at is null;
    if v_tienda is null then
        raise exception 'Lista inexistente' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_escritura(v_tienda);

    for r in select a.id_tpv from public.app_dat_lista_precio_tpv a
              where a.id_lista = p_id_lista order by a.id_tpv
    loop
        perform public.fn_lista_precio_evento(
            p_id_lista, null, r.id_tpv, 'desasignar_tpv',
            jsonb_build_object('id_tpv', r.id_tpv), null, v_origen, p_client_uuid);
    end loop;
    delete from public.app_dat_lista_precio_tpv where id_lista = p_id_lista;

    update public.app_dat_lista_precio
       set deleted_at = now(), es_activa = false, updated_by = auth.uid()
     where id = p_id_lista;

    perform public.fn_lista_precio_evento(
        p_id_lista, null, null, 'eliminar_lista', null, null, v_origen, p_client_uuid);

    v_result := jsonb_build_object('success', true, 'id_lista', p_id_lista);
    return public.fn_lista_precio_idempotencia_cerrar(p_client_uuid, v_result);
end
$fn$;

-- -----------------------------------------------------------------------------
-- 7. Historial paginado (D18)
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_historial(
    p_id_lista     bigint,
    p_id_producto  bigint      default null,
    p_desde        timestamptz default null,
    p_hasta        timestamptz default null,
    p_limite       integer     default 50,
    p_pagina       integer     default 1
)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_tienda bigint;
    v_limite integer := least(greatest(coalesce(p_limite, 50), 1), 200);
    v_pagina integer := greatest(coalesce(p_pagina, 1), 1);
    v_total  bigint;
    v_eventos jsonb;
begin
    v_tienda := public.fn_lista_precio_tienda(p_id_lista);
    if v_tienda is null then
        raise exception 'Lista inexistente' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_escritura(v_tienda);

    select count(*) into v_total
      from public.app_dat_lista_precio_evento e
     where e.id_lista = p_id_lista
       and (p_id_producto is null or e.id_producto = p_id_producto)
       and (p_desde is null or e.created_at >= p_desde)
       and (p_hasta is null or e.created_at <= p_hasta);

    select coalesce(jsonb_agg(x order by x ->> 'created_at' desc, (x ->> 'id')::bigint desc), '[]'::jsonb)
      into v_eventos
      from (
        select jsonb_build_object(
                   'id', e.id, 'accion', e.accion,
                   'id_producto', e.id_producto, 'id_tpv', e.id_tpv,
                   'valor_anterior', e.valor_anterior, 'valor_nuevo', e.valor_nuevo,
                   'uuid_usuario', e.uuid_usuario, 'origen', e.origen,
                   'id_lote', e.id_lote, 'created_at', e.created_at) as x
          from public.app_dat_lista_precio_evento e
         where e.id_lista = p_id_lista
           and (p_id_producto is null or e.id_producto = p_id_producto)
           and (p_desde is null or e.created_at >= p_desde)
           and (p_hasta is null or e.created_at <= p_hasta)
         order by e.created_at desc, e.id desc
        offset (v_pagina - 1) * v_limite
        limit v_limite
      ) t;

    return jsonb_build_object(
        'success', true, 'total', v_total, 'pagina', v_pagina,
        'limite', v_limite, 'eventos', v_eventos);
end
$fn$;

-- -----------------------------------------------------------------------------
-- 8. Listas donde está un producto (D29)
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_por_producto(p_id_producto bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_tienda bigint;
    v_listas jsonb;
begin
    select pr.id_tienda into v_tienda
      from public.app_dat_producto pr
     where pr.id = p_id_producto and pr.deleted_at is null;
    if v_tienda is null then
        raise exception 'Producto inexistente' using errcode = '22023';
    end if;
    perform public.fn_lista_precio_exigir_lectura(v_tienda);

    select coalesce(jsonb_agg(
               jsonb_build_object(
                   'id_lista', l.id_lista,
                   'nombre', lp.nombre,
                   'es_activa', lp.es_activa,
                   'usd', l.precio_venta_usd,
                   'cup', case when tasa.v is null then null
                               else public.fn_lista_precio_redondear(
                                        l.precio_venta_usd * tasa.v,
                                        public.fn_lista_precio_metodo(lp.id_tienda)) end,
                   'tasa', tasa.v,
                   'tpvs', coalesce((
                       select jsonb_agg(jsonb_build_object(
                                  'id_tpv', t.id, 'denominacion', t.denominacion)
                              order by t.id)
                         from public.app_dat_lista_precio_tpv a
                         join public.app_dat_tpv t on t.id = a.id_tpv
                        where a.id_lista = l.id_lista), '[]'::jsonb))
               order by lp.nombre), '[]'::jsonb)
      into v_listas
      from public.app_dat_lista_precio_producto l
      join public.app_dat_lista_precio lp on lp.id = l.id_lista
      cross join lateral (
          select public.fn_lista_precio_tasa(lp.id_tienda) as v) tasa
     where l.id_producto = p_id_producto
       and lp.deleted_at is null;

    return jsonb_build_object('success', true, 'id_producto', p_id_producto,
                              'listas', v_listas);
end
$fn$;

-- -----------------------------------------------------------------------------
-- 9. Listado para el admin (resumen por lista, con conteos y aviso de tasa)
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_listar(p_id_tienda bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_tasa numeric;
    v_listas jsonb;
begin
    perform public.fn_lista_precio_exigir_lectura(p_id_tienda);
    v_tasa := public.fn_lista_precio_tasa(p_id_tienda);

    select coalesce(jsonb_agg(
               jsonb_build_object(
                   'id_lista', lp.id,
                   'nombre', lp.nombre,
                   'descripcion', lp.descripcion,
                   'es_activa', lp.es_activa,
                   'productos', (select count(*) from public.app_dat_lista_precio_producto p
                                  where p.id_lista = lp.id),
                   'tpvs', coalesce((
                       select jsonb_agg(jsonb_build_object('id_tpv', t.id,
                                                           'denominacion', t.denominacion)
                                        order by t.id)
                         from public.app_dat_lista_precio_tpv a
                         join public.app_dat_tpv t on t.id = a.id_tpv
                        where a.id_lista = lp.id), '[]'::jsonb),
                   'created_at', lp.created_at,
                   'updated_at', lp.updated_at)
               order by lp.es_activa desc, lower(lp.nombre)), '[]'::jsonb)
      into v_listas
      from public.app_dat_lista_precio lp
     where lp.id_tienda = p_id_tienda
       and lp.deleted_at is null;

    return jsonb_build_object('success', true, 'id_tienda', p_id_tienda,
                              'tasa', v_tasa,
                              'metodo_redondeo', public.fn_lista_precio_metodo(p_id_tienda),
                              'listas', v_listas);
end
$fn$;

-- -----------------------------------------------------------------------------
-- 10. Privilégios
-- -----------------------------------------------------------------------------
revoke all on function public.fn_lista_precio_guardar(uuid, bigint, bigint, text, text, boolean, text) from public, anon;
revoke all on function public.fn_lista_precio_items_guardar(uuid, bigint, jsonb, text) from public, anon;
revoke all on function public.fn_lista_precio_agregar_categoria(uuid, bigint, bigint, bigint, boolean, text) from public, anon;
revoke all on function public.fn_lista_precio_ajuste_porcentaje(uuid, bigint, numeric, bigint[], text) from public, anon;
revoke all on function public.fn_lista_precio_asignar_tpv(uuid, bigint, bigint[], text) from public, anon;
revoke all on function public.fn_lista_precio_eliminar(uuid, bigint, text) from public, anon;
revoke all on function public.fn_lista_precio_historial(bigint, bigint, timestamptz, timestamptz, integer, integer) from public, anon;
revoke all on function public.fn_lista_precio_por_producto(bigint) from public, anon;
revoke all on function public.fn_lista_precio_listar(bigint) from public, anon;

grant execute on function public.fn_lista_precio_guardar(uuid, bigint, bigint, text, text, boolean, text) to authenticated;
grant execute on function public.fn_lista_precio_items_guardar(uuid, bigint, jsonb, text) to authenticated;
grant execute on function public.fn_lista_precio_agregar_categoria(uuid, bigint, bigint, bigint, boolean, text) to authenticated;
grant execute on function public.fn_lista_precio_ajuste_porcentaje(uuid, bigint, numeric, bigint[], text) to authenticated;
grant execute on function public.fn_lista_precio_asignar_tpv(uuid, bigint, bigint[], text) to authenticated;
grant execute on function public.fn_lista_precio_eliminar(uuid, bigint, text) to authenticated;
grant execute on function public.fn_lista_precio_historial(bigint, bigint, timestamptz, timestamptz, integer, integer) to authenticated;
grant execute on function public.fn_lista_precio_por_producto(bigint) to authenticated;
grant execute on function public.fn_lista_precio_listar(bigint) to authenticated;

commit;
