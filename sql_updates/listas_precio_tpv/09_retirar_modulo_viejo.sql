-- =============================================================================
-- Listas de precios por TPV — F8: retirar el módulo viejo (DESTRUCTIVO)
--
-- NO se ejecuta solo: exige una confirmación explícita en la sesión.
--   begin;
--   select set_config('lista_precio.f8_confirmado', 'si', true);
--   \i 09_retirar_modulo_viejo.sql     -- (o pegar el contenido en la misma sesión)
--
-- Requisitos previos (ver APLICAR.md):
--   1. `07_backup_app_dat_precio_tpv_main.sql` aplicado o guardado fuera del repo
--      (main tiene 4 filas; newa, 0).
--   2. F0 aplicado (`08_f0_neutralizar_modulo_viejo.sql`): el módulo ya no es
--      usable, así que retirarlo no cambia el comportamiento del cliente.
--   3. El cliente nuevo (`ventiq_app`) publicado: ya no llama a estas funciones
--      ni escribe en esta tabla.
--
-- Qué se retira:
--   * las 4 policies `m01_precio_tpv_*`
--   * la tabla `app_dat_precio_tpv`
--   * `fn_m01_resolver_precio_tpv`, `fn_m01_guardar_precio_tpv` y
--     `fn_admin_caja_precio_tpv_offline`
--   * los helpers `fn_m01_tienda_precio_tpv` / `fn_m01_tienda_de_tpv` **solo si
--     quedan sin dependencias**; si algo los usa todavía, se conservan y el
--     script lo avisa.
--
-- Aviso al negocio: la configuración del módulo NO se migra. La tienda 227
-- (TPV 239, productos 11151 y 11152) tendrá que volver a configurar sus precios
-- con listas de precios.
-- =============================================================================
begin;

do $f8$
declare
    v_confirmado text := coalesce(current_setting('lista_precio.f8_confirmado', true), '');
    v_filas      bigint;
    v_deps       text;
begin
    if v_confirmado <> 'si' then
        raise exception
            'F8 no confirmado. Ejecuta antes: select set_config(''lista_precio.f8_confirmado'', ''si'', true);'
            using errcode = '42501';
    end if;

    if to_regclass('public.app_dat_precio_tpv') is null then
        raise notice 'F8: app_dat_precio_tpv ya no existe; nada que retirar del módulo viejo.';
        return;
    end if;

    execute 'select count(*) from public.app_dat_precio_tpv' into v_filas;
    if v_filas > 0 then
        raise notice 'F8: la tabla tiene % filas. Comprueba que están en 07_backup_app_dat_precio_tpv_main.sql antes de continuar.', v_filas;
    end if;

    -- Dependencias ajenas al propio módulo: si algo más la usa, se aborta para
    -- revisarlo a mano en vez de romperlo en silencio. Los índices y el toast
    -- propios se ignoran: se retiran con la tabla.
    select string_agg(distinct format('%s (%s)', c.relname, c.relkind), ', ')
      into v_deps
      from pg_depend d
      join pg_class c on c.oid = d.objid
     where d.refobjid = 'public.app_dat_precio_tpv'::regclass
       and d.deptype in ('n', 'a')
       and c.relkind not in ('i', 't', 'I')
       and c.oid <> 'public.app_dat_precio_tpv'::regclass;

    if v_deps is not null then
        raise exception 'F8 abortado: estos objetos dependen de app_dat_precio_tpv: %', v_deps;
    end if;
end
$f8$;

-- 1. Policies (idempotente)
drop policy if exists m01_precio_tpv_leer       on public.app_dat_precio_tpv;
drop policy if exists m01_precio_tpv_insertar   on public.app_dat_precio_tpv;
drop policy if exists m01_precio_tpv_actualizar on public.app_dat_precio_tpv;
drop policy if exists m01_precio_tpv_borrar     on public.app_dat_precio_tpv;

-- 2. Funciones del módulo (firmas exactas)
drop function if exists public.fn_m01_resolver_precio_tpv(bigint, bigint);
drop function if exists public.fn_m01_guardar_precio_tpv(bigint, bigint, numeric, numeric);
drop function if exists public.fn_admin_caja_precio_tpv_offline(uuid, bigint, bigint, numeric, date, bigint);

-- 3. Tabla
drop table if exists public.app_dat_precio_tpv;

-- 4. Helpers de tienda: solo si ya nadie los usa
do $helpers$
declare
    v_deps text;
begin
    select string_agg(distinct format('%s (%s)', c.relname, c.relkind), ', ')
      into v_deps
      from pg_depend d
      join pg_proc p on p.oid = d.refobjid
      join pg_class c on c.oid = d.objid
     where p.proname in ('fn_m01_tienda_precio_tpv', 'fn_m01_tienda_de_tpv')
       and p.pronamespace = 'public'::regnamespace
       and d.deptype in ('n', 'a');

    if v_deps is not null then
        raise notice 'F8: se conservan fn_m01_tienda_* porque aún los usa: %', v_deps;
    else
        drop function if exists public.fn_m01_tienda_precio_tpv(bigint, bigint);
        drop function if exists public.fn_m01_tienda_de_tpv(bigint);
        raise notice 'F8: helpers fn_m01_tienda_* retirados (sin dependencias).';
    end if;
end
$helpers$;

commit;

-- Verificación después de F8 (debe devolver 0 filas en las dos):
--   select * from pg_class where relname = 'app_dat_precio_tpv';
--   select p.proname from pg_proc p
--    where p.pronamespace = 'public'::regnamespace
--      and p.proname in ('fn_m01_resolver_precio_tpv','fn_m01_guardar_precio_tpv',
--                        'fn_admin_caja_precio_tpv_offline');
