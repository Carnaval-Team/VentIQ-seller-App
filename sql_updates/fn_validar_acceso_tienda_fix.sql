-- Fase 2a (tercera pasada) — la causa raíz de "Error obteniendo resumen de marketing".
--
-- `fn_validar_acceso_tienda` hacía:
--     JOIN app_dat_tienda t ... AND t.activa = true
-- y `app_dat_tienda` no tiene columna `activa` (tiene `estado`, un código de
-- texto: '16', '04', '02', ...). Cualquier RPC que validara acceso lanzaba
-- 42703, y los `EXCEPTION WHEN OTHERS` de marketing lo convertían en una frase
-- genérica. Además solo miraba `app_dat_gerente`: dueño, supervisor, almacenero
-- y superadmin quedaban fuera.
--
-- Nueva regla, sin inventar semántica de `estado`: hay acceso si el usuario es
-- superadmin activo o está vinculado a esa tienda por cualquiera de sus roles.
-- La suspensión por suscripción la sigue resolviendo SubscriptionGuardService.
--
-- No toca datos ni tablas.

create or replace function public.fn_validar_acceso_tienda(
    p_id_tienda bigint,
    p_uuid_usuario uuid default auth.uid()
)
returns boolean
language plpgsql
as $function$
begin
    if p_uuid_usuario is null then
        return false;
    end if;

    if not exists (select 1 from app_dat_tienda t where t.id = p_id_tienda) then
        return false;
    end if;

    return
        exists (
            select 1 from app_dat_superadmin s
            where s.uuid = p_uuid_usuario and s.activo
        )
        or exists (
            select 1 from app_dat_dueno d
            where d.uuid = p_uuid_usuario and d.id_tienda = p_id_tienda
        )
        or exists (
            select 1 from app_dat_gerente g
            where g.uuid = p_uuid_usuario and g.id_tienda = p_id_tienda
        )
        or exists (
            select 1 from app_dat_supervisor v
            where v.uuid = p_uuid_usuario and v.id_tienda = p_id_tienda
        )
        or exists (
            select 1 from app_dat_almacenero a
            join app_dat_almacen al on al.id = a.id_almacen
            where a.uuid = p_uuid_usuario and al.id_tienda = p_id_tienda
        );
end;
$function$;
