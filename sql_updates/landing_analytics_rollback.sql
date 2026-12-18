-- ============================================================================
-- ROLLBACK de sql_updates/landing_analytics.sql
-- ----------------------------------------------------------------------------
-- Deja el proyecto como estaba: sin tabla y sin funciones de analítica.
-- Pierde los eventos guardados. Úsalo solo si hay que deshacer la instalación.
-- ============================================================================

begin;

drop function if exists public.fn_landing_purgar_eventos(integer);
drop function if exists public.fn_landing_metricas(integer);
drop function if exists public.fn_track_landing_event(text, text, text, text, text, text, text);
drop function if exists public.fn_landing_track(jsonb);

drop table if exists public.app_dat_landing_evento;

commit;
