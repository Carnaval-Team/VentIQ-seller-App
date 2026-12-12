-- ============================================================================
-- verificar_cadena_base_no_ultima.sql
-- ============================================================================
-- Verificación de 20261210110000_cadena_base_no_ultima.sql (solo lectura).
--
-- La prueba de fondo es vender un plato cuyo ingrediente esté en gramos
-- («Pan con jamon», «Pan con mayonesa», «Plato de spaguetti», 12738). Esto es
-- lo que se puede comprobar antes.
-- ============================================================================

-- ────────────────────────────────────────────────────────────────────────────
-- 1) Los dos validadores quedaron migrados
--    Esperado: 2 filas en `ok`.
-- ────────────────────────────────────────────────────────────────────────────
select 'fn_ingrediente_base_alcanzable' as funcion,
       case when p.prosrc like '%v_factores[v_base_idx] <> 1%'
             and p.prosrc not like '%v_factores[v_n] <> 1%'
             and p.prosrc not like '%v_base_idx <> v_n%'
            then 'ok' else 'FALTA' end as estado
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'fn_ingrediente_base_alcanzable'
union all
select 'fn_planificar_entrega_fisica_v2',
       case when p.prosrc like '%WHERE v_factores[g] = 1)%'
             and p.prosrc like '%AND v_factores[v_i] <> 1 AND v_s[v_i]%'
             and p.prosrc like '%IF v_factores[v_t] = 1 AND v_t > 1 THEN%'
             and p.prosrc like '%AND v_factores[v_t] <> 1 AND p_cantidad <> trunc(p_cantidad)%'
             and p.prosrc not like '%v_factores[v_n] <> 1 OR EXISTS%'
             and p.prosrc not like '%AND v_i < v_n AND v_s[v_i]%'
             and p.prosrc not like '%AND v_t < v_n AND p_cantidad%'
             and p.prosrc not like '%IF v_t = v_n AND v_t > 1 THEN%'
            then 'ok' else 'FALTA' end
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname = 'fn_planificar_entrega_fisica_v2';

-- ────────────────────────────────────────────────────────────────────────────
-- 2) No queda ninguna otra función asumiendo «la base al final»
--    Esperado: 0 filas.
-- ────────────────────────────────────────────────────────────────────────────
select p.proname
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname <> 'fn_ingrediente_base_alcanzable'
   and p.proname <> 'fn_planificar_entrega_fisica_v2'
   and (p.prosrc like '%v_factores[v_n]%'
        or p.prosrc like '%v_t = v_n%'
        or p.prosrc like '%v_i < v_n%'
        or p.prosrc like '%v_t < v_n%')
 order by p.proname;

-- ────────────────────────────────────────────────────────────────────────────
-- 3) La cadena del caso reportado NO se toca
--    Esperado: nivel 1 = Unidad (base, factor 1), nivel 2 = Gramo (0.002).
--    Es decir: se arregla el validador, no los datos.
-- ────────────────────────────────────────────────────────────────────────────
select p.id, p.denominacion, f.nivel, f.nombre, f.factor_rel, f.es_base
  from public.app_dat_producto p
  cross join lateral public.fn_presentaciones_producto(p.id) f
 where p.id in (12724, 12735, 12746, 12748, 12749)
 order by p.id, f.nivel;

-- ────────────────────────────────────────────────────────────────────────────
-- 4) El validador acepta la cadena (requiere rol authenticated)
--    Antes devolvía INVALID_PRESENTATION_CHAIN. Esperado ahora: status success.
--    Si el rol es de solo lectura, saltar este bloque y probar la venta.
-- ────────────────────────────────────────────────────────────────────────────
-- select public.fn_ingrediente_base_alcanzable(12748, 244, 'almacen', 50);
--   -> esperado: {"status":"success", "presentacion_base":"Unidad", ...}

-- ────────────────────────────────────────────────────────────────────────────
-- 5) La disponibilidad de los platos sigue igual
--    Esperado: «Pan con jamon» 50 (lo limita el pan).
-- ────────────────────────────────────────────────────────────────────────────
-- begin;
-- set local role authenticated;
-- select set_config('request.jwt.claim.sub', 'd203832a-c66f-4824-9559-4db53d245459', true);
-- select public.fn_disponibilidad_plato(12726, 186);
-- rollback;

-- ────────────────────────────────────────────────────────────────────────────
-- 6) Prueba de fondo: cobrar los cuatro platos y comprobar el descuento
--    Platos: 12726, 12738, 12747, 12750 (tienda 200, TPV 1 = 186).
--    Después, revisar los movimientos:
-- ────────────────────────────────────────────────────────────────────────────
-- select ip.id_producto, p.denominacion, ip.cantidad_inicial, ip.cantidad_final,
--        ip.origen_cambio, ip.created_at
--   from public.app_dat_inventario_productos ip
--   join public.app_dat_producto p on p.id = ip.id_producto
--  where ip.id_producto in (12724, 12735, 12746, 12748, 12749)
--    and ip.created_at > now() - interval '1 hour'
--  order by ip.created_at desc;