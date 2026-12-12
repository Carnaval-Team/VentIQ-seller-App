-- =============================================================================
-- Listas de precios por TPV — F5a · Publicar la versión obligatoria
-- Plan: tasks/plan_listas_precios_tpv.md §4.5 (D16) · casos §7.4
-- Cliente: ventiq_app (guardián `lib/services/mandatory_update_gate.dart`)
--
-- NO lo ejecuta la app. Se aplica a mano, primero en newa
-- (mcp__supabase-debug__*) y después se entrega el mismo archivo para main.
-- No escribe en ninguna tabla del módulo de listas: solo publica la fila de
-- versión que hace que `fn_check_update` devuelva `obligatoria = true`.
--
-- ── TODO: rellenar version ──────────────────────────────────────────────────
-- Los dos valores del bloque `do` de abajo tienen que coincidir EXACTAMENTE
-- con el `version: X.Y.Z+build` de `ventiq_app/pubspec.yaml` de la compilación
-- que se entrega:
--     v_version → X.Y.Z        (version_actual y version_minima)
--     v_build   → build        (build_number)
--
-- `version_minima` va IGUAL a la versión publicada: todo build anterior queda
-- obligado a actualizar. `actualizacion_obligatoria = true` es el interruptor
-- explícito de D16.
--
-- Cómo lo lee el cliente:
--   hay_actualizacion = build_number publicado > build del dispositivo
--   obligatoria       = actualizacion_obligatoria
--                       or fn_version_menor(version_instalada, version_minima)
-- El guardián bloquea solo si `hay_actualizacion AND obligatoria`; una fila
-- obligatoria con el mismo build instalado no bloquea (no hay nada que
-- instalar).
--
-- ── Reversión ──────────────────────────────────────────────────────────────
-- Basta con `activa = false` o `actualizacion_obligatoria = false` en la fila
-- (bloque comentado al final). Un dispositivo que ya quedó bloqueado y no
-- tiene red sigue bloqueado con el veredicto cacheado hasta la siguiente
-- comprobación con conexión; eso es deliberado (G3).
-- =============================================================================
begin;

do $publicar$
declare
    v_app     constant text    := 'ventiq_app';
    -- TODO: rellenar version — versión exacta de ventiq_app/pubspec.yaml
    v_version constant text    := 'TODO_VERSION';
    -- TODO: rellenar version — build_number exacto de ventiq_app/pubspec.yaml
    v_build   constant integer := null;

    v_build_publicado integer;
begin
    if v_version = 'TODO_VERSION' or v_build is null then
        raise exception
            'F5a: rellena v_version y v_build en este script con el '
            'version+build de ventiq_app/pubspec.yaml antes de ejecutarlo.';
    end if;

    if v_version !~ '^[0-9]+\.[0-9]+\.[0-9]+$' then
        raise exception
            'F5a: v_version (%) no tiene la forma X.Y.Z', v_version;
    end if;

    select max(v.build_number) into v_build_publicado
      from public.app_versiones v
     where v.app_name = v_app
       and v.activa = true;

    if v_build_publicado is not null and v_build <= v_build_publicado then
        raise exception
            'F5a: el build % no es mayor que el último publicado (%). '
            'Si la versión ya está publicada y solo falta hacerla obligatoria, '
            'usa el bloque comentado «marcar obligatoria una versión ya '
            'publicada» al final de este archivo.',
            v_build, v_build_publicado;
    end if;

    if exists (
        select 1 from public.app_versiones v
         where v.app_name = v_app
           and v.build_number = v_build
    ) then
        raise exception
            'F5a: ya existe una fila de % con build %. No se duplica.',
            v_app, v_build;
    end if;

    insert into public.app_versiones (
        app_name,
        version_actual,
        version_minima,
        build_number,
        actualizacion_obligatoria,
        fecha_lanzamiento,
        activa
    ) values (
        v_app,
        v_version,
        v_version,   -- version_minima igual a la publicada: todo lo anterior obliga
        v_build,
        true,
        now(),
        true
    );

    raise notice
        'F5a: publicada % % (build %) como actualización OBLIGATORIA.',
        v_app, v_version, v_build;
end
$publicar$;

commit;

-- -----------------------------------------------------------------------------
-- Comprobación después de publicar (solo lectura)
-- -----------------------------------------------------------------------------
-- select id, app_name, version_actual, version_minima, build_number,
--        actualizacion_obligatoria, fecha_lanzamiento, activa
--   from public.app_versiones
--  where app_name = 'ventiq_app' and activa = true
--  order by build_number desc, id desc
--  limit 5;
--
-- -- Debe devolver hay_actualizacion = true y obligatoria = true para un TPV
-- -- con un build anterior al publicado:
-- select public.fn_check_update(
--     'ventiq_app',
--     '<version_instalada_del_dispositivo>',
--     <build_instalado_del_dispositivo>
-- ) as veredicto;
--
-- -----------------------------------------------------------------------------
-- Marcar obligatoria una versión YA publicada
-- (usar solo si el build ya está en `app_versiones`; si no, el `do` de arriba
-- falla a propósito)
-- -----------------------------------------------------------------------------
-- update public.app_versiones
--    set actualizacion_obligatoria = true,
--        version_minima            = version_actual
--  where app_name = 'ventiq_app'
--    and build_number = <build_publicado>
--    and activa = true;
--
-- -----------------------------------------------------------------------------
-- Reversión: dejar de bloquear
-- -----------------------------------------------------------------------------
-- update public.app_versiones
--    set actualizacion_obligatoria = false
--  where app_name = 'ventiq_app'
--    and build_number = <build_publicado>;
--
-- -- o retirar la versión entera:
-- update public.app_versiones
--    set activa = false
--  where app_name = 'ventiq_app'
--    and build_number = <build_publicado>;
