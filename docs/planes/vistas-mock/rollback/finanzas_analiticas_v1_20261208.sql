-- Rollback de sql_updates/finanzas_analiticas_v1.sql (fase 4, 2026-12-08).
-- Elimina las fachadas y las dos tablas nuevas. No toca las RPC analíticas que
-- se reutilizan (fn_analisis_ventas_filtrado, fn_reporte_ventas_gananciasv5,
-- fn_analisis_productos_venta3, fn_top_utilidad_productos,
-- fn_productos_utilidad_negativa, get_margenes_comerciales_by_tienda,
-- get_inventario_analisis_tienda_json, fn_fdi_reporte_caja).
--
-- Ojo: el `grant` a authenticated y el `revoke` a anon de esas funciones NO se
-- revierten aquí; volver a conceder EXECUTE a anon reabriría la fuga.

drop function if exists public.fn_fin_resolver_aprobacion(bigint, smallint, text);
drop function if exists public.fn_fin_listar_aprobaciones(bigint, smallint);
drop function if exists public.fn_fin_reporte_rentabilidad(bigint, date, date);
drop function if exists public.fn_fin_presupuesto_vs_real(bigint, date);
drop function if exists public.fn_fin_flujo_caja(bigint, integer, integer);
drop function if exists public.fn_fin_tendencias(bigint, integer);
drop function if exists public.fn_fin_rentabilidad_productos(bigint, date, date, integer);
drop function if exists public.fn_fin_resumen(bigint, date, date);
drop function if exists public.fn_fin_guardia(bigint);

drop table if exists public.app_cont_aprobacion_gastos;
drop table if exists public.app_cont_presupuesto;
