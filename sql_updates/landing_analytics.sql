-- ============================================================================
-- ANALÍTICA DEL SITIO PÚBLICO (ventiq_landing / inventtia.com)
-- ----------------------------------------------------------------------------
-- Qué hace
--   · Guarda los eventos del sitio en app_dat_landing_evento.
--   · fn_landing_track(jsonb)         -> escribe un evento (llamable con anon).
--   · fn_landing_metricas(dias)       -> devuelve los agregados ya calculados
--                                        (llamable con anon; solo datos agregados,
--                                        sin URLs completas, sin user agents, sin
--                                        identificadores de sesión ni de visitante).
--   · fn_landing_purgar_eventos(dias) -> retención (solo service_role).
--   · fn_track_landing_event(...)     -> compatibilidad con el tracking.js
--                                        anterior, que llamaba a esta firma.
--
-- Seguridad
--   RLS activa y SIN policies: la tabla no se puede leer ni escribir directo
--   desde PostgREST. Todo pasa por las funciones SECURITY DEFINER, que corren
--   como el dueño (postgres) y por eso no pasan por RLS.
--
-- Privacidad
--   No se guarda IP ni geolocalización. El identificador de visitante es un UUID
--   aleatorio del navegador (localStorage), no vinculable a una persona.
--   No se guardan parámetros de búsqueda de la URL: solo la ruta.
--
-- Aplicar en newa primero. Para main, este mismo archivo.
-- ============================================================================

begin;

-- ---------------------------------------------------------------- 1. TABLA --

create table if not exists public.app_dat_landing_evento (
  id            bigint generated always as identity primary key,
  tipo          text        not null,
  pagina        text,
  titulo        text,
  seccion       text,
  app_slug      text,
  codigo        text,
  destino       text,
  fuente        text,                    -- host del referrer, no la URL entera
  utm_source    text,
  utm_medium    text,
  utm_campaign  text,
  plataforma    text,                    -- Android / iOS / Desktop
  navegador     text,
  idioma        text,
  pantalla      text,                    -- 390x844
  sesion_id     text,
  visitante_id  text,
  user_agent    text,
  valor         numeric,                 -- segundos de permanencia, % de scroll
  metadata      jsonb       not null default '{}'::jsonb,
  creado_en     timestamptz not null default now(),
  constraint app_dat_landing_evento_tipo_ck check (tipo in (
    'page_view', 'seccion_vista', 'apk_download', 'store_click', 'web_app_click',
    'enlace_saliente', 'contacto_iniciado', 'scroll', 'tiempo',
    'referral_visit', 'referral_copy_ok', 'referral_copy_fail', 'otro'
  ))
);

comment on table  public.app_dat_landing_evento is
  'Eventos del sitio público inventtia.com. Solo se escribe por fn_landing_track; RLS sin policies.';
comment on column public.app_dat_landing_evento.tipo is
  'page_view | seccion_vista | apk_download | store_click | web_app_click | enlace_saliente | contacto_iniciado | scroll | tiempo | otro';
comment on column public.app_dat_landing_evento.fuente is
  'Host del referrer de entrada (google.com, instagram.com...). NULL = directo.';
comment on column public.app_dat_landing_evento.visitante_id is
  'UUID aleatorio del navegador (localStorage). No identifica a una persona.';

create index if not exists app_dat_landing_evento_creado_idx
  on public.app_dat_landing_evento (creado_en desc);
create index if not exists app_dat_landing_evento_tipo_creado_idx
  on public.app_dat_landing_evento (tipo, creado_en desc);
create index if not exists app_dat_landing_evento_visitante_idx
  on public.app_dat_landing_evento (visitante_id)
  where visitante_id is not null;
create index if not exists app_dat_landing_evento_app_idx
  on public.app_dat_landing_evento (app_slug, tipo)
  where app_slug is not null;

-- Una vista por sesión y página: recargar o volver atrás no infla el número.
create unique index if not exists app_dat_landing_evento_pageview_uidx
  on public.app_dat_landing_evento (sesion_id, pagina)
  where tipo = 'page_view' and sesion_id is not null;

alter table public.app_dat_landing_evento enable row level security;
revoke all on public.app_dat_landing_evento from anon, authenticated;

-- ------------------------------------------------------------ 2. INGESTA --

create or replace function public.fn_landing_track(p_evento jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_tipo      text;
  v_sesion    text;
  v_visitante text;
  v_pagina    text;
  v_valor     numeric;
  v_recientes integer;
begin
  if p_evento is null or jsonb_typeof(p_evento) <> 'object' then
    return jsonb_build_object('ok', false, 'motivo', 'payload_invalido');
  end if;

  -- Tope de tamaño: el payload legítimo ronda 1 KB.
  if length(p_evento::text) > 4000 then
    return jsonb_build_object('ok', false, 'motivo', 'payload_grande');
  end if;

  v_tipo := lower(btrim(coalesce(p_evento ->> 'tipo', '')));
  if v_tipo = '' then
    return jsonb_build_object('ok', false, 'motivo', 'tipo_requerido');
  end if;
  v_tipo := left(v_tipo, 40);
  if v_tipo not in (
    'page_view', 'seccion_vista', 'apk_download', 'store_click', 'web_app_click',
    'enlace_saliente', 'contacto_iniciado', 'scroll', 'tiempo',
    'referral_visit', 'referral_copy_ok', 'referral_copy_fail', 'otro'
  ) then
    -- Un evento desconocido no rompe nada: se guarda como 'otro' y se
    -- conserva el nombre original en metadata.tipo_original. (jsonb_set no
    -- crea la clave intermedia, así que se reescribe el objeto entero.)
    p_evento := jsonb_set(
      p_evento,
      '{metadata}',
      case
        when jsonb_typeof(p_evento -> 'metadata') = 'object' then (p_evento -> 'metadata')
        else '{}'::jsonb
      end || jsonb_build_object('tipo_original', v_tipo),
      true
    );
    v_tipo := 'otro';
  end if;

  v_sesion    := nullif(left(btrim(coalesce(p_evento ->> 'sesion_id', '')), 64), '');
  v_visitante := nullif(left(btrim(coalesce(p_evento ->> 'visitante_id', '')), 64), '');
  v_pagina    := nullif(left(btrim(coalesce(p_evento ->> 'pagina', '')), 200), '');

  -- Freno anti-abuso barato: un navegador real no genera 240 eventos por minuto.
  if v_sesion is not null then
    select count(*) into v_recientes
    from public.app_dat_landing_evento
    where sesion_id = v_sesion
      and creado_en > now() - interval '1 minute';

    if v_recientes >= 240 then
      return jsonb_build_object('ok', false, 'motivo', 'demasiados_eventos');
    end if;
  end if;

  -- `scroll` y `tiempo` mandan el número en `valor`.
  begin
    v_valor := nullif(p_evento ->> 'valor', '')::numeric;
  exception when others then
    v_valor := null;
  end;
  if v_valor is not null and (v_valor < 0 or v_valor > 86400) then
    v_valor := null;
  end if;

  insert into public.app_dat_landing_evento (
    tipo, pagina, titulo, seccion, app_slug, codigo, destino, fuente,
    utm_source, utm_medium, utm_campaign, plataforma, navegador, idioma,
    pantalla, sesion_id, visitante_id, user_agent, valor, metadata
  ) values (
    v_tipo,
    v_pagina,
    nullif(left(btrim(coalesce(p_evento ->> 'titulo', '')), 200), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'seccion', '')), 80), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'app_slug', '')), 60), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'codigo', '')), 120), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'destino', '')), 40), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'fuente', '')), 120), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'utm_source', '')), 120), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'utm_medium', '')), 120), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'utm_campaign', '')), 120), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'plataforma', '')), 20), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'navegador', '')), 40), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'idioma', '')), 20), ''),
    nullif(left(btrim(coalesce(p_evento ->> 'pantalla', '')), 20), ''),
    v_sesion,
    v_visitante,
    nullif(left(btrim(coalesce(p_evento ->> 'user_agent', '')), 400), ''),
    v_valor,
    case
      when jsonb_typeof(p_evento -> 'metadata') = 'object'
        then (p_evento -> 'metadata')
      else '{}'::jsonb
    end
  )
  on conflict do nothing;

  return jsonb_build_object('ok', true, 'tipo', v_tipo);
end;
$$;

comment on function public.fn_landing_track(jsonb) is
  'Registra un evento del sitio público. Llamable con anon. Valida tipo, trunca textos y limita a 240 eventos/minuto por sesión.';

-- Compatibilidad: la versión anterior de tracking.js llamaba a esta firma.
create or replace function public.fn_track_landing_event(
  p_event_type text,
  p_code       text default null,
  p_platform   text default null,
  p_user_agent text default null,
  p_page_url   text default null,
  p_referrer   text default null,
  p_session_id text default null
)
returns jsonb
language sql
security definer
set search_path = public, pg_temp
as $$
  select public.fn_landing_track(jsonb_build_object(
    'tipo',       p_event_type,
    'codigo',     p_code,
    'plataforma', p_platform,
    'user_agent', p_user_agent,
    'pagina',     nullif(regexp_replace(coalesce(p_page_url, ''), '^[a-z]+://[^/]+', ''), ''),
    'fuente',     nullif(regexp_replace(coalesce(p_referrer, ''), '^[a-z]+://([^/?#]+).*$', '\1'), ''),
    'sesion_id',  p_session_id
  ));
$$;

comment on function public.fn_track_landing_event(text, text, text, text, text, text, text) is
  'Compatibilidad con el tracking.js previo. Mapea a fn_landing_track.';

-- -------------------------------------------------------- 3. AGREGADOS --

create or replace function public.fn_landing_metricas(p_dias integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_dias        integer := least(greatest(coalesce(p_dias, 30), 1), 365);
  v_dia_hasta   date    := (now() at time zone 'America/Havana')::date;
  v_dia_desde   date    := v_dia_hasta - (v_dias - 1);
  v_desde_ts    timestamptz := (v_dia_desde::timestamp at time zone 'America/Havana');
  v_historico   jsonb;
  v_periodo     jsonb;
  v_por_dia     jsonb := '[]'::jsonb;
  v_por_app     jsonb := '[]'::jsonb;
  v_por_pagina  jsonb := '[]'::jsonb;
  v_por_plat    jsonb := '[]'::jsonb;
  v_por_fuente  jsonb := '[]'::jsonb;
  v_por_seccion jsonb := '[]'::jsonb;
  v_por_enlace  jsonb := '[]'::jsonb;
  v_por_campana jsonb := '[]'::jsonb;
begin
  -- Totales de toda la vida del sitio.
  select jsonb_build_object(
    'visitas',    count(*) filter (where tipo = 'page_view'),
    'visitantes', count(distinct coalesce(visitante_id, sesion_id)) filter (where tipo = 'page_view'),
    'sesiones',   count(distinct coalesce(sesion_id, visitante_id)) filter (where tipo = 'page_view'),
    'descargas',  count(*) filter (where tipo = 'apk_download'),
    'contactos',  count(*) filter (where tipo = 'contacto_iniciado'),
    'desde',      min(creado_en)
  )
  into v_historico
  from public.app_dat_landing_evento;

  -- Totales del periodo pedido.
  select jsonb_build_object(
    'visitas',          count(*) filter (where tipo = 'page_view'),
    'visitantes',       count(distinct coalesce(visitante_id, sesion_id)) filter (where tipo = 'page_view'),
    'sesiones',         count(distinct coalesce(sesion_id, visitante_id)) filter (where tipo = 'page_view'),
    'descargas',        count(*) filter (where tipo = 'apk_download'),
    'contactos',        count(*) filter (where tipo = 'contacto_iniciado'),
    'clics_tienda',     count(*) filter (where tipo = 'store_click'),
    'clics_web',        count(*) filter (where tipo = 'web_app_click'),
    'clics_whatsapp',   count(*) filter (where tipo = 'enlace_saliente' and destino = 'whatsapp'),
    'tiempo_medio_seg', round(coalesce(avg(valor) filter (where tipo = 'tiempo'), 0), 1),
    'scroll_medio',     round(coalesce(avg(valor) filter (where tipo = 'scroll'), 0), 0),
    'tasa_descarga',    case
                          when count(distinct coalesce(visitante_id, sesion_id)) filter (where tipo = 'page_view') > 0
                            then round(
                              (count(*) filter (where tipo = 'apk_download'))::numeric
                              / (count(distinct coalesce(visitante_id, sesion_id)) filter (where tipo = 'page_view')),
                              4)
                          else 0
                        end
  )
  into v_periodo
  from public.app_dat_landing_evento
  where creado_en >= v_desde_ts;

  -- Serie diaria (incluye días sin eventos, para que el gráfico no mienta).
  with dias as (
    select generate_series(v_dia_desde, v_dia_hasta, interval '1 day')::date as dia
  ), agg as (
    select (creado_en at time zone 'America/Havana')::date as dia,
           count(*) filter (where tipo = 'page_view')    as visitas,
           count(distinct coalesce(visitante_id, sesion_id))
             filter (where tipo = 'page_view')           as visitantes,
           count(*) filter (where tipo = 'apk_download') as descargas,
           count(*) filter (where tipo = 'contacto_iniciado') as contactos
    from public.app_dat_landing_evento
    where creado_en >= v_desde_ts
    group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'fecha',      d.dia::text,
           'visitas',    coalesce(a.visitas, 0),
           'visitantes', coalesce(a.visitantes, 0),
           'descargas',  coalesce(a.descargas, 0),
           'contactos',  coalesce(a.contactos, 0)
         ) order by d.dia), '[]'::jsonb)
  into v_por_dia
  from dias d left join agg a on a.dia = d.dia;

  -- Descargas por app.
  select coalesce(jsonb_agg(jsonb_build_object(
           'app',      s.app_slug,
           'descargas', s.descargas
         ) order by s.descargas desc, s.app_slug), '[]'::jsonb)
  into v_por_app
  from (
    select coalesce(app_slug, 'otro') as app_slug, count(*) as descargas
    from public.app_dat_landing_evento
    where tipo = 'apk_download' and creado_en >= v_desde_ts
    group by 1
  ) s;

  -- Páginas más visitadas.
  select coalesce(jsonb_agg(jsonb_build_object(
           'pagina',     s.pagina,
           'visitas',    s.visitas,
           'visitantes', s.visitantes
         ) order by s.visitas desc, s.pagina), '[]'::jsonb)
  into v_por_pagina
  from (
    select coalesce(pagina, '(desconocida)') as pagina,
           count(*) as visitas,
           count(distinct coalesce(visitante_id, sesion_id)) as visitantes
    from public.app_dat_landing_evento
    where tipo = 'page_view' and creado_en >= v_desde_ts
    group by 1
    order by 2 desc
    limit 12
  ) s;

  -- Plataformas.
  select coalesce(jsonb_agg(jsonb_build_object(
           'plataforma', s.plataforma,
           'visitas',    s.visitas
         ) order by s.visitas desc, s.plataforma), '[]'::jsonb)
  into v_por_plat
  from (
    select coalesce(plataforma, 'Desconocido') as plataforma, count(*) as visitas
    from public.app_dat_landing_evento
    where tipo = 'page_view' and creado_en >= v_desde_ts
    group by 1
  ) s;

  -- Fuente de entrada.
  select coalesce(jsonb_agg(jsonb_build_object(
           'fuente',  s.fuente,
           'visitas', s.visitas
         ) order by s.visitas desc, s.fuente), '[]'::jsonb)
  into v_por_fuente
  from (
    select coalesce(fuente, 'directo') as fuente, count(*) as visitas
    from public.app_dat_landing_evento
    where tipo = 'page_view' and creado_en >= v_desde_ts
    group by 1
    order by 2 desc
    limit 10
  ) s;

  -- Secciones que la gente llega a ver.
  select coalesce(jsonb_agg(jsonb_build_object(
           'seccion',  s.seccion,
           'sesiones', s.sesiones
         ) order by s.sesiones desc, s.seccion), '[]'::jsonb)
  into v_por_seccion
  from (
    select coalesce(seccion, '(sin nombre)') as seccion,
           count(distinct coalesce(sesion_id, visitante_id)) as sesiones
    from public.app_dat_landing_evento
    where tipo = 'seccion_vista' and creado_en >= v_desde_ts
    group by 1
    order by 2 desc
    limit 10
  ) s;

  -- Salidas: WhatsApp, correo, teléfono, Play Store.
  select coalesce(jsonb_agg(jsonb_build_object(
           'destino', s.destino,
           'clics',   s.clics
         ) order by s.clics desc, s.destino), '[]'::jsonb)
  into v_por_enlace
  from (
    select coalesce(destino, 'otro') as destino, count(*) as clics
    from public.app_dat_landing_evento
    where tipo = 'enlace_saliente' and creado_en >= v_desde_ts
    group by 1
  ) s;

  -- Campañas (utm_source + utm_campaign) declaradas en la URL de entrada.
  select coalesce(jsonb_agg(jsonb_build_object(
           'campana', s.campana,
           'visitas', s.visitas
         ) order by s.visitas desc, s.campana), '[]'::jsonb)
  into v_por_campana
  from (
    select concat_ws(' · ', utm_source, utm_campaign) as campana, count(*) as visitas
    from public.app_dat_landing_evento
    where tipo = 'page_view'
      and creado_en >= v_desde_ts
      and (utm_source is not null or utm_campaign is not null)
    group by 1
    order by 2 desc
    limit 10
  ) s;

  return jsonb_build_object(
    'generado_en', now(),
    'dias',        v_dias,
    'desde',       v_dia_desde::text,
    'hasta',       v_dia_hasta::text,
    'historico',   v_historico,
    'periodo',     v_periodo,
    'por_dia',     v_por_dia,
    'por_app',     v_por_app,
    'por_pagina',  v_por_pagina,
    'por_plataforma', v_por_plat,
    'por_fuente',  v_por_fuente,
    'por_seccion', v_por_seccion,
    'por_enlace',  v_por_enlace,
    'por_campana', v_por_campana
  );
end;
$$;

comment on function public.fn_landing_metricas(integer) is
  'Agregados del sitio público para los últimos N días (1-365) más el histórico. Llamable con anon: no expone URLs completas, user agents ni identificadores.';

-- ----------------------------------------------------------- 4. RETENCIÓN --

create or replace function public.fn_landing_purgar_eventos(p_dias integer default 730)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_dias     integer := greatest(coalesce(p_dias, 730), 30);
  v_borrados integer;
begin
  delete from public.app_dat_landing_evento
  where creado_en < now() - make_interval(days => v_dias);
  get diagnostics v_borrados = row_count;
  return v_borrados;
end;
$$;

comment on function public.fn_landing_purgar_eventos(integer) is
  'Borra eventos más viejos que N días (mínimo 30). Solo service_role.';

-- --------------------------------------------------------- 5. PERMISOS --

revoke all on function public.fn_landing_track(jsonb) from public;
revoke all on function public.fn_track_landing_event(text, text, text, text, text, text, text) from public;
revoke all on function public.fn_landing_metricas(integer) from public;
revoke all on function public.fn_landing_purgar_eventos(integer) from public;

grant execute on function public.fn_landing_track(jsonb) to anon, authenticated, service_role;
grant execute on function public.fn_track_landing_event(text, text, text, text, text, text, text)
  to anon, authenticated, service_role;
grant execute on function public.fn_landing_metricas(integer) to anon, authenticated, service_role;
grant execute on function public.fn_landing_purgar_eventos(integer) to service_role;

commit;
