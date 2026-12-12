-- =============================================================================
-- Listas de precios por TPV — Endurecimiento de privilegios (aditivo)
--
-- Por qué existe: en Supabase, las funciones nuevas heredan de los privilegios
-- por defecto de `public` la ejecución para `PUBLIC` y `anon`. Los `REVOKE`
-- explícitos de 02/03/04 cubren las que se crean en esos archivos, pero:
--   * `fn_lista_precio_touch` (trigger) se crea en 01 y no lleva revoke;
--   * cualquier función añadida después (p. ej. el helper de 11) nace abierta si
--     el `ALTER DEFAULT PRIVILEGES` del proyecto no está endurecido;
--   * y al aplicar por partes es fácil dejar una sin revocar (pasó en newa: 8
--     funciones quedaron ejecutables por `anon`).
--
-- Este script recorre TODAS las funciones `public.fn_lista_precio_%` y les deja
-- el mismo contrato: sin `PUBLIC`, sin `anon`, con `authenticated` y `service_role`.
-- Es idempotente y no depende de la lista, así que sirve también para main.
--
-- Nota: las RPC son SECURITY DEFINER con guarda de rol dentro del cuerpo; esto es
-- la segunda barrera, no la única.
-- =============================================================================
begin;

do $do$
declare
    r record;
begin
    for r in
        select p.oid::regprocedure as firma
          from pg_proc p
          join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'public'
           and p.proname like 'fn_lista_precio_%'
         order by p.proname
    loop
        execute format('revoke all on function %s from public, anon', r.firma);
        execute format('grant execute on function %s to authenticated, service_role', r.firma);
    end loop;
end
$do$;

commit;

-- Verificación (debe devolver 0):
--   select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--    where n.nspname = 'public' and p.proname like 'fn_lista_precio_%'
--      and (coalesce(p.proacl::text,'') like '%anon=%'
--           or coalesce(p.proacl::text,'') like '{=X%');
