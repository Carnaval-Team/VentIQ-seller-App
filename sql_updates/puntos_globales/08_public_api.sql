-- ════════════════════════════════════════════════════════════════════════════
-- PUNTOS GLOBALES — 08 API PÚBLICA (wrappers)
-- ════════════════════════════════════════════════════════════════════════════
--
-- POR QUÉ EXISTE ESTE ARCHIVO
--   PostgREST solo expone los schemas de `pgrst.db_schemas`. En este proyecto
--   vale `public, channel_tv` (comprobado en `pg_db_role_setting` del rol
--   `authenticator`), así que `pts` NO es alcanzable desde `supabase.rpc(...)`.
--
--   En vez de exigir un cambio en el panel (Settings → API → Exposed schemas)
--   que habría que repetir en cada entorno y que se puede olvidar, se publica
--   una API fina en `public` con prefijo `fn_pts_`. Las tablas siguen aisladas
--   en `pts`; lo único que vive en `public` son estas fachadas.
--
-- POR QUÉ `security invoker`
--   `auth.uid()` se lee de `request.jwt.claims` (un GUC de sesión), no del rol,
--   así que el usuario sigue siendo el mismo dentro de la función destino, que
--   ya es `security definer` y valida permisos. Invoker evita ampliar
--   privilegios por accidente en la fachada.
--
-- REVERSIBILIDAD
--   drop function if exists public.fn_pts_*;
--   (borrar solo las fachadas; el schema `pts` queda intacto)
-- ════════════════════════════════════════════════════════════════════════════

-- ── Programa ───────────────────────────────────────────────────────────────

create or replace function public.fn_pts_config()
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select to_jsonb(c) from pts.pts_config c where c.id = 1;
$function$;

-- ── Billetera del usuario ──────────────────────────────────────────────────

create or replace function public.fn_pts_mi_wallet()
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_mi_wallet();
$function$;

create or replace function public.fn_pts_reclamar(p_codigo text)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_reclamar(p_codigo);
$function$;

-- ── TPV ────────────────────────────────────────────────────────────────────

create or replace function public.fn_pts_registrar_reclamo(
  p_token uuid,
  p_id_operacion bigint
)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_registrar_reclamo(p_token, p_id_operacion);
$function$;

create or replace function public.fn_pts_puntos_de_venta(p_id_operacion bigint)
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_puntos_de_venta(p_id_operacion);
$function$;

-- ── Administración de tienda ───────────────────────────────────────────────

create or replace function public.fn_pts_admin_listar_reglas(p_id_tienda bigint)
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_listar_reglas(p_id_tienda);
$function$;

create or replace function public.fn_pts_admin_guardar_regla(p_payload jsonb)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_guardar_regla(p_payload);
$function$;

create or replace function public.fn_pts_admin_eliminar_regla(p_id bigint)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_eliminar_regla(p_id);
$function$;

create or replace function public.fn_pts_admin_listar_precios(p_id_tienda bigint)
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_listar_precios(p_id_tienda);
$function$;

create or replace function public.fn_pts_admin_guardar_precio(p_payload jsonb)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_guardar_precio(p_payload);
$function$;

create or replace function public.fn_pts_admin_eliminar_precio(p_id bigint)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_eliminar_precio(p_id);
$function$;

create or replace function public.fn_pts_pasivo(p_id_tienda bigint default null)
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_pasivo(p_id_tienda);
$function$;

-- ── Superadmin ─────────────────────────────────────────────────────────────

create or replace function public.fn_pts_admin_obtener_config()
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_obtener_config();
$function$;

create or replace function public.fn_pts_admin_guardar_config(p_payload jsonb)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_guardar_config(p_payload);
$function$;

create or replace function public.fn_pts_admin_ajustar_puntos(
  p_uuid_usuario uuid,
  p_puntos integer,
  p_motivo text
)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_ajustar_puntos(p_uuid_usuario, p_puntos, p_motivo);
$function$;

create or replace function public.fn_pts_admin_listar_entidades()
returns jsonb
language sql
stable
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_listar_entidades();
$function$;

create or replace function public.fn_pts_admin_guardar_entidad(p_payload jsonb)
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_admin_guardar_entidad(p_payload);
$function$;

create or replace function public.fn_pts_procesar_vencimientos()
returns jsonb
language sql
volatile
security invoker
set search_path to 'pts','public'
as $function$
  select pts.fn_procesar_vencimientos();
$function$;

-- ══ Permisos ═════════════════════════════════════════════════════════════════
-- Mismo criterio que en `pts`: nada para `anon`, y solo las de usuario para
-- `authenticated`. Las fachadas son invoker, así que el permiso real lo sigue
-- decidiendo la función destino.

do $grants$
declare
  v_fn text;
begin
  foreach v_fn in array array[
    'public.fn_pts_config()',
    'public.fn_pts_mi_wallet()',
    'public.fn_pts_reclamar(text)',
    'public.fn_pts_registrar_reclamo(uuid, bigint)',
    'public.fn_pts_puntos_de_venta(bigint)',
    'public.fn_pts_admin_listar_reglas(bigint)',
    'public.fn_pts_admin_guardar_regla(jsonb)',
    'public.fn_pts_admin_eliminar_regla(bigint)',
    'public.fn_pts_admin_listar_precios(bigint)',
    'public.fn_pts_admin_guardar_precio(jsonb)',
    'public.fn_pts_admin_eliminar_precio(bigint)',
    'public.fn_pts_pasivo(bigint)',
    'public.fn_pts_admin_obtener_config()',
    'public.fn_pts_admin_guardar_config(jsonb)',
    'public.fn_pts_admin_ajustar_puntos(uuid, integer, text)',
    'public.fn_pts_admin_listar_entidades()',
    'public.fn_pts_admin_guardar_entidad(jsonb)',
    'public.fn_pts_procesar_vencimientos()'
  ]
  loop
    execute format('revoke all on function %s from public, anon', v_fn);
    execute format('grant execute on function %s to authenticated, service_role', v_fn);
  end loop;
end
$grants$;

notify pgrst, 'reload schema';
