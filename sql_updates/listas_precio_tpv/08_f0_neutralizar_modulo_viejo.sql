-- =============================================================================
-- Listas de precios por TPV — F0: neutralizar el módulo viejo (seguridad)
-- Plan §3.4 paso 1. Aplicar en newa y en main ANTES del DROP (F8).
--
-- Por qué: `fn_admin_caja_precio_tpv_offline` es SECURITY DEFINER sin ninguna
-- guarda de rol ni de tienda: cualquier usuario autenticado puede escribir
-- precios por TPV de cualquier tienda. Mientras la tabla exista, el hueco sigue
-- abierto. Este script NO borra nada: deja la función lanzando «módulo retirado»
-- con el mismo nombre, firma, DEFAULTs, search_path y privilegios.
--
-- Efecto esperado (S19): la llamada falla para cualquier rol con SQLSTATE 0A000.
-- El cliente `ventiq_app` de Admin Lite tiene un fallback a escritura directa
-- sobre la tabla; ese fallback se elimina en F6 y el DROP llega en F8.
-- =============================================================================
begin;

create or replace function public.fn_admin_caja_precio_tpv_offline(
    p_client_uuid     uuid,
    p_id_producto     bigint,
    p_id_tpv          bigint,
    p_precio_venta_cup numeric,
    p_fecha_desde     date   default current_date,
    p_id_precio       bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog, public'
as $fn$
begin
    raise exception
        'MODULO_RETIRADO: los precios por TPV se gestionan con listas de precios (fn_lista_precio_*).'
        using errcode = '0A000';
end
$fn$;

comment on function public.fn_admin_caja_precio_tpv_offline(uuid, bigint, bigint, numeric, date, bigint) is
    'Retirada (F0 del plan de listas de precios): siempre falla con MODULO_RETIRADO.';

-- Los privilegios se conservan a propósito: quien llame debe recibir el error
-- de módulo retirado, no un 42501 que parezca un fallo de permisos.
revoke all on function public.fn_admin_caja_precio_tpv_offline(uuid, bigint, bigint, numeric, date, bigint) from public, anon;
grant execute on function public.fn_admin_caja_precio_tpv_offline(uuid, bigint, bigint, numeric, date, bigint) to authenticated, service_role;

commit;
