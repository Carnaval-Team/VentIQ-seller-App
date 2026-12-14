-- =============================================================================
-- Listas de precios por TPV — F1.2 Helpers
-- Plan: tasks/plan_listas_precios_tpv.md §2, §3.2 · Contrato: 00_contrato.md §2
-- Requiere: 01_tablas_listas_precio.sql
-- Entorno: newa (mcp__supabase-debug__*) y entrega para main. Idempotente.
-- =============================================================================
begin;

-- -----------------------------------------------------------------------------
-- 1. Redondeo del CUP de lista (D20)
--    Réplica de trg_round_precio_venta_cup CON la diferencia decidida en D20:
--    con NO_REDONDEAR el CUP de lista se redondea al entero más cercano.
--    El trigger del precio general NO se modifica.
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_redondear(
    p_valor  numeric,
    p_metodo text
)
returns numeric
language sql
immutable
set search_path to 'pg_catalog'
as $fn$
    select round(
        case upper(coalesce(nullif(btrim(p_metodo), ''), 'NO_REDONDEAR'))
            when 'REDONDEAR_POR_DEFECTO'          then round(p_valor, 0)
            when 'REDONDEAR_POR_EXCESO'           then ceil(p_valor)
            when 'REDONDEAR_A_MULT_5_POR_DEFECTO' then round(p_valor / 5.0, 0) * 5
            when 'REDONDEAR_A_MULT_5_POR_EXCESO'  then ceil(p_valor / 5.0) * 5
            -- NO_REDONDEAR y cualquier valor desconocido: entero más cercano (D20).
            else round(p_valor, 0)
        end, 2)::numeric(18,2)
$fn$;

comment on function public.fn_lista_precio_redondear(numeric, text) is
    'D20: CUP de una lista de precios. NO_REDONDEAR => entero más cercano (a diferencia del precio general).';

-- -----------------------------------------------------------------------------
-- 2. Método de redondeo y tasa de la tienda (D2, D15)
-- -----------------------------------------------------------------------------
-- Devuelve SIEMPRE un método: si la tienda no tiene fila de configuración (pasa:
-- una tienda recién creada puede no tenerla) el resultado no puede ser NULL,
-- porque el cliente recibiría `metodo_redondeo: null` y no sabría qué hacer.
create or replace function public.fn_lista_precio_metodo(p_id_tienda bigint)
returns text
language sql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
    select coalesce(
               (select nullif(btrim(ct.metodo_redondeo_precio_venta), '')
                  from public.app_dat_configuracion_tienda ct
                 where ct.id_tienda = p_id_tienda),
               'NO_REDONDEAR')
$fn$;

create or replace function public.fn_lista_precio_tasa(p_id_tienda bigint)
returns numeric
language sql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
    select public.fn_tasa_cambio('USD', 'CUP', p_id_tienda)
$fn$;

comment on function public.fn_lista_precio_tasa(bigint) is
    'D15: tasa USD->CUP vigente de la tienda. NULL = la tienda no puede vender CUP con precio de lista.';

-- -----------------------------------------------------------------------------
-- 3. Guardas de rol/tienda
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_exigir_escritura(p_id_tienda bigint)
returns void
language plpgsql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
begin
    if auth.uid() is null then
        raise exception 'Sesion requerida' using errcode = '42501';
    end if;
    if p_id_tienda is null
       or public.fn_config_tienda_puede_escribir(p_id_tienda) is distinct from true then
        raise exception 'Solicitud no autorizada' using errcode = '42501';
    end if;
end
$fn$;

create or replace function public.fn_lista_precio_exigir_lectura(p_id_tienda bigint)
returns void
language plpgsql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
begin
    if auth.uid() is null then
        raise exception 'Sesion requerida' using errcode = '42501';
    end if;
    if p_id_tienda is null
       or public.fn_config_tienda_puede_leer(p_id_tienda) is distinct from true then
        raise exception 'Solicitud no autorizada' using errcode = '42501';
    end if;
end
$fn$;

-- -----------------------------------------------------------------------------
-- 4. Lista activa asignada a un TPV (D1, D19)
--    Devuelve NULL si no hay asignación, si la lista está borrada o si está
--    inactiva: para el TPV es como si no existiera.
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_activa_de_tpv(p_id_tpv bigint)
returns bigint
language sql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
    select lp.id
      from public.app_dat_lista_precio_tpv a
      join public.app_dat_lista_precio lp on lp.id = a.id_lista
     where a.id_tpv = p_id_tpv
       and lp.deleted_at is null
       and lp.es_activa
$fn$;

-- Versión que incluye la lista inactiva (para que el administrador pueda verla).
create or replace function public.fn_lista_precio_asignada_de_tpv(p_id_tpv bigint)
returns bigint
language sql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
    select a.id_lista
      from public.app_dat_lista_precio_tpv a
      join public.app_dat_lista_precio lp on lp.id = a.id_lista
     where a.id_tpv = p_id_tpv
       and lp.deleted_at is null
$fn$;

-- -----------------------------------------------------------------------------
-- 5. version de la carga del TPV (S17): cambia si cambia la lista, la
--    asignación, la tasa, el método o los ítems.
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_version(p_id_tpv bigint)
returns text
language sql
stable
security definer
set search_path to 'pg_catalog'
as $fn$
    select md5(concat_ws('|',
        coalesce(lp.id::text, '-'),
        coalesce(lp.es_activa::text, '-'),
        coalesce(lp.updated_at::text, '-'),
        coalesce(public.fn_lista_precio_tasa(lp.id_tienda)::text, '-'),
        coalesce(public.fn_lista_precio_metodo(lp.id_tienda), '-'),
        coalesce((select count(*)::text
                    from public.app_dat_lista_precio_producto p
                   where p.id_lista = lp.id), '0'),
        coalesce((select sum(p.precio_venta_usd)::text
                    from public.app_dat_lista_precio_producto p
                   where p.id_lista = lp.id), '0'),
        coalesce((select max(p.updated_at)::text
                    from public.app_dat_lista_precio_producto p
                   where p.id_lista = lp.id), '-')))
      from public.app_dat_lista_precio lp
     where lp.id = public.fn_lista_precio_asignada_de_tpv(p_id_tpv)
$fn$;

comment on function public.fn_lista_precio_version(bigint) is
    'S17: huella de la carga del TPV. El cliente bloquea si la version difiere de la cacheada.';

-- -----------------------------------------------------------------------------
-- 6. Evento de historial (privado; solo lo llaman las RPC)
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_evento(
    p_id_lista       bigint,
    p_id_producto    bigint default null,
    p_id_tpv         bigint default null,
    p_accion         text   default 'editar_lista',
    p_valor_anterior jsonb  default null,
    p_valor_nuevo    jsonb  default null,
    p_origen         text   default 'admin',
    p_client_uuid    uuid   default null,
    p_id_lote        uuid   default null
)
returns void
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_tienda bigint;
    v_origen text := case when p_origen in ('admin','admin_lite','sistema')
                          then p_origen else 'sistema' end;
begin
    select lp.id_tienda into v_tienda
      from public.app_dat_lista_precio lp
     where lp.id = p_id_lista;

    if v_tienda is null then
        raise exception 'Lista inexistente' using errcode = '22023';
    end if;

    insert into public.app_dat_lista_precio_evento
        (id_lista, id_tienda, id_producto, id_tpv, accion, valor_anterior,
         valor_nuevo, uuid_usuario, origen, client_uuid, id_lote)
    values
        (p_id_lista, v_tienda, p_id_producto, p_id_tpv, p_accion, p_valor_anterior,
         p_valor_nuevo, auth.uid(), v_origen, p_client_uuid, p_id_lote);
end
$fn$;

-- -----------------------------------------------------------------------------
-- 7. Idempotencia de la cola offline
--    Abre: devuelve NULL si el client_uuid es nuevo (y registra la solicitud) o
--    el resultado guardado si es un replay. Comprueba tipo y usuario.
--    Cierra: guarda el resultado para que un replay lo devuelva tal cual.
-- -----------------------------------------------------------------------------
create or replace function public.fn_lista_precio_idempotencia_abrir(
    p_client_uuid uuid,
    p_tipo        text,
    p_payload     jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_actor uuid := auth.uid();
    v_row   public.app_dat_operacion_offline_idempotencia;
begin
    if p_client_uuid is null then
        return null;
    end if;
    if p_tipo is null or p_tipo not like 'lista_precio_%' then
        raise exception 'Tipo de idempotencia invalido' using errcode = '22023';
    end if;

    -- Serializa reintentos concurrentes del mismo client_uuid.
    perform pg_advisory_xact_lock(hashtextextended(p_client_uuid::text, 7743));

    select * into v_row
      from public.app_dat_operacion_offline_idempotencia i
     where i.client_uuid = p_client_uuid;

    if found then
        if v_row.tipo is distinct from p_tipo then
            raise exception 'client_uuid reutilizado con otro tipo'
                using errcode = '42501';
        end if;
        if v_row.uuid_usuario is not null and v_row.uuid_usuario is distinct from v_actor then
            raise exception 'client_uuid reutilizado por otro usuario'
                using errcode = '42501';
        end if;
        -- Replay: se devuelve el resultado original marcado como idempotente.
        return coalesce(v_row.m01_solicitud -> 'resultado',
                        jsonb_build_object('success', true))
               || jsonb_build_object('idempotent', true);
    end if;

    insert into public.app_dat_operacion_offline_idempotencia
        (client_uuid, id_operacion, tipo, uuid_usuario, m01_solicitud)
    values
        (p_client_uuid, 0, p_tipo, v_actor,
         jsonb_build_object('params', coalesce(p_payload, '{}'::jsonb)));

    return null;
end
$fn$;

create or replace function public.fn_lista_precio_idempotencia_cerrar(
    p_client_uuid uuid,
    p_resultado   jsonb
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $fn$
declare
    v_resultado jsonb := coalesce(p_resultado, '{}'::jsonb)
                        || jsonb_build_object('idempotent', false);
begin
    if p_client_uuid is not null then
        update public.app_dat_operacion_offline_idempotencia
           set m01_solicitud = coalesce(m01_solicitud, '{}'::jsonb)
                               || jsonb_build_object('resultado', v_resultado)
         where client_uuid = p_client_uuid;
    end if;
    return v_resultado;
end
$fn$;

-- -----------------------------------------------------------------------------
-- 8. Privilegios
-- -----------------------------------------------------------------------------
revoke all on function public.fn_lista_precio_redondear(numeric, text)   from public, anon;
revoke all on function public.fn_lista_precio_metodo(bigint)             from public, anon;
revoke all on function public.fn_lista_precio_tasa(bigint)               from public, anon;
revoke all on function public.fn_lista_precio_exigir_escritura(bigint)   from public, anon;
revoke all on function public.fn_lista_precio_exigir_lectura(bigint)     from public, anon;
revoke all on function public.fn_lista_precio_activa_de_tpv(bigint)      from public, anon;
revoke all on function public.fn_lista_precio_asignada_de_tpv(bigint)    from public, anon;
revoke all on function public.fn_lista_precio_version(bigint)            from public, anon;
revoke all on function public.fn_lista_precio_evento(bigint, bigint, bigint, text, jsonb, jsonb, text, uuid, uuid) from public, anon;
revoke all on function public.fn_lista_precio_idempotencia_abrir(uuid, text, jsonb) from public, anon;
revoke all on function public.fn_lista_precio_idempotencia_cerrar(uuid, jsonb)      from public, anon;

grant execute on function public.fn_lista_precio_redondear(numeric, text) to authenticated;
grant execute on function public.fn_lista_precio_metodo(bigint)           to authenticated;
grant execute on function public.fn_lista_precio_tasa(bigint)             to authenticated;
grant execute on function public.fn_lista_precio_activa_de_tpv(bigint)    to authenticated;
grant execute on function public.fn_lista_precio_version(bigint)          to authenticated;

commit;
